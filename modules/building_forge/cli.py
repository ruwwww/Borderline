"""Command-line interface for Building Forge.

Subcommands:
  - `solve`: Solve a BuildingSpec JSON (or preset style) into a validated Building IR (`*_plan.json` / `*.ir.json`).
  - `validate`: Strictly validate one or more Building IR JSON files.
  - `patch`: Apply a declarative JSON patch to an existing Building IR and re-validate.
  - `bake`: Compile one or more Building IR JSON files in a SINGLE Blender 5.1+ batch invocation.
  - `bake-kit`: Solve, validate, and batch-bake the full Cambodia x Thailand architectural kit.
"""

from __future__ import annotations

import argparse
import glob
import json
import sys
from pathlib import Path
from typing import Any


def _expand_paths(patterns: list[str]) -> list[Path]:
    paths: list[Path] = []
    for pat in patterns:
        if any(ch in pat for ch in ("*", "?", "[")):
            matched = sorted(glob.glob(pat))
            if not matched:
                paths.append(Path(pat))
            else:
                paths.extend(Path(m) for m in matched)
        else:
            paths.append(Path(pat))
    return paths

from .blender_compiler import compile_batch_with_blender
from .schema import KIT_SPECS, PRESET_DEFAULTS, preset_spec
from .solver import solve_building
from .validator import patch_ir, validate_ir


def _cmd_solve(args: argparse.Namespace) -> int:
    if args.spec:
        spec = json.loads(Path(args.spec).read_text(encoding="utf-8"))
    else:
        overrides: dict[str, Any] = {}
        if args.id:
            overrides["id"] = args.id
        if args.label:
            overrides["label"] = args.label
        if args.size:
            overrides["size"] = [float(args.size[0]), float(args.size[1])]
        if args.stories is not None:
            overrides["stories"] = int(args.stories)
        if args.story_height is not None:
            overrides["story_height"] = float(args.story_height)
        if args.roof_style:
            overrides["roof_style"] = args.roof_style
        if args.veranda_depth is not None:
            overrides["veranda_depth"] = float(args.veranda_depth)
        if args.balcony_access is not None:
            overrides["balcony_access"] = args.balcony_access
        if args.balcony_depth is not None:
            overrides["balcony_depth"] = float(args.balcony_depth)
        if args.balcony_railing_height is not None:
            overrides["balcony_railing_height"] = float(args.balcony_railing_height)
        if args.room_density is not None:
            overrides["room_density"] = args.room_density
        if args.window_density is not None:
            overrides["window_density"] = float(args.window_density)
        if args.seed is not None:
            overrides["seed"] = int(args.seed)
        if args.save_blend:
            overrides["save_blend"] = True
        spec = preset_spec(args.style, overrides)

    res = solve_building(spec)
    if not res["ok"]:
        print(json.dumps({"ok": False, "reason": res["reason"], "diagnostics": res.get("diagnostics")}, indent=2), file=sys.stderr)
        return 1

    ir = res["ir"]
    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(ir, indent=2), encoding="utf-8")
    print(
        f"[solve] OK id={ir['id']} style={ir['style']} size={ir['size']} stories={ir['stories']} "
        f"headroom={ir['validation']['min_headroom']:.2f}m blondel={ir['validation']['blondel']:.3f}m -> {out_path}"
    )
    return 0


def _cmd_validate(args: argparse.Namespace) -> int:
    all_ok = True
    for p in _expand_paths(args.ir_files):
        ir = json.loads(p.read_text(encoding="utf-8"))
        val = validate_ir(ir)
        status = "OK" if val["ok"] else "FAIL"
        print(
            f"[validate] {status} {p} (headroom={val['min_headroom']:.2f}m, blondel={val['blondel']:.3f}m)"
        )
        if not val["ok"]:
            all_ok = False
            for err in val["errors"]:
                print(f"  - {err}", file=sys.stderr)
    return 0 if all_ok else 1


def _cmd_patch(args: argparse.Namespace) -> int:
    ir_path = Path(args.ir)
    ir = json.loads(ir_path.read_text(encoding="utf-8"))
    if args.patch_json:
        patch = json.loads(args.patch_json)
    else:
        patch = json.loads(Path(args.patch).read_text(encoding="utf-8"))

    try:
        patched = patch_ir(ir, patch, strict=not args.no_strict)
    except ValueError as exc:
        print(f"[patch] FAIL: {exc}", file=sys.stderr)
        return 1

    out_path = Path(args.out) if args.out else ir_path
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(patched, indent=2), encoding="utf-8")
    print(f"[patch] OK -> {out_path} (valid={patched['validation']['ok']})")
    return 0


def _cmd_bake(args: argparse.Namespace) -> int:
    jobs: list[dict[str, Any]] = []
    for ir_path_raw in _expand_paths(args.ir_files):
        ir_path = ir_path_raw.resolve()
        ir = json.loads(ir_path.read_text(encoding="utf-8"))
        val = validate_ir(ir)
        if not val["ok"]:
            print(f"[bake] Validation failed for {ir_path}: {val['errors']}", file=sys.stderr)
            return 1
        out_dir = Path(args.out_dir).resolve() / ir["id"] if args.out_dir else ir_path.parent
        save_blend = bool(args.save_blend or ir.get("assets", {}).get("blend"))
        jobs.append({
            "ir_path": str(ir_path),
            "out_dir": str(out_dir),
            "save_blend": save_blend,
            "bake_gi": bool(args.bake_gi),
            "gi_samples": int(args.gi_samples),
            "gi_res": args.gi_res,
        })

    report = compile_batch_with_blender(jobs, blender_exe=args.blender)
    for item in report.get("compiled", []):
        blend_note = f" + {Path(item['blend']).name}" if item.get("blend") else ""
        gi_note = " [GI+AO UV2]" if item.get("gi", {}).get("enabled") else ""
        print(
            f"[bake] {item['id']}: "
            f"shell={item['shell']['triangles']} tris ({item['shell']['bytes']:,} B), "
            f"fitout={item['fitout']['triangles']} tris ({item['fitout']['bytes']:,} B){blend_note}{gi_note}"
        )
    return 0


def _cmd_bake_kit(args: argparse.Namespace) -> int:
    out_root = Path(args.out_dir).resolve()
    out_root.mkdir(parents=True, exist_ok=True)

    selected_ids = set(args.only) if args.only else None
    save_blend_ids = set(args.save_blend_ids or [])
    bake_gi = not bool(args.no_bake_gi)
    jobs: list[dict[str, Any]] = []
    manifest_summary: list[dict[str, Any]] = []

    for spec in KIT_SPECS:
        bld_id = spec["id"]
        if selected_ids and bld_id not in selected_ids:
            continue
        spec_copy = dict(spec)
        if args.save_blend or bld_id in save_blend_ids:
            spec_copy["save_blend"] = True

        res = solve_building(spec_copy)
        if not res["ok"]:
            print(f"[bake-kit] SAT solve failed for {bld_id}: {res['reason']}", file=sys.stderr)
            return 1

        ir = res["ir"]
        bld_dir = out_root / bld_id
        bld_dir.mkdir(parents=True, exist_ok=True)
        plan_path = bld_dir / f"{bld_id}_plan.json"
        plan_path.write_text(json.dumps(ir, indent=2), encoding="utf-8")

        save_blend = bool(spec_copy.get("save_blend", False))
        jobs.append({
            "ir_path": str(plan_path),
            "out_dir": str(bld_dir),
            "save_blend": save_blend,
            "bake_gi": bake_gi,
            "gi_samples": int(args.gi_samples),
            "gi_res": args.gi_res,
        })
        manifest_summary.append({
            "id": bld_id,
            "style": ir["style"],
            "size": ir["size"],
            "stories": ir["stories"],
            "plan_json": str(plan_path),
        })

    if not jobs:
        print("[bake-kit] No buildings matched filter.", file=sys.stderr)
        return 1

    mode_str = f"Cycles GI+AO UV2 ({args.gi_samples} spp)" if bake_gi else "standard PBR"
    print(f"[bake-kit] Solved & validated {len(jobs)} buildings. Running single-batch Blender compile ({mode_str})...")
    report = compile_batch_with_blender(jobs, blender_exe=args.blender)

    for item in report.get("compiled", []):
        blend_note = f" + {Path(item['blend']).name}" if item.get("blend") else ""
        gi_maps = item.get("gi", {}).get("maps", {})
        gi_note = ""
        if gi_maps:
            s_m = gi_maps.get("ShellMesh", {})
            f_m = gi_maps.get("FitOutMesh", {})
            gi_note = f" | GI/AO({s_m.get('resolution','?')}px/{f_m.get('resolution','?')}px, ao={f_m.get('ao_mean',0):.2f})"
        print(
            f"  OK {item['id']:18s} | "
            f"shell: {item['shell']['triangles']:5d} tris ({item['shell']['bytes']:9,d} B) | "
            f"fitout: {item['fitout']['triangles']:5d} tris ({item['fitout']['bytes']:9,d} B){gi_note}{blend_note}"
        )
    print(f"[bake-kit] Done -> {out_root}")
    return 0


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="building_forge",
        description="Standalone Python + Blender 5.1 procedural architectural building forge.",
    )
    sub = p.add_subparsers(dest="command", required=True)

    # solve
    ps = sub.add_parser("solve", help="Solve a BuildingSpec into a validated Semantic Building IR JSON.")
    ps.add_argument("--spec", help="Path to input BuildingSpec JSON file.")
    ps.add_argument("--style", default="shophouse", choices=sorted(PRESET_DEFAULTS.keys()), help="Preset style if --spec is omitted.")
    ps.add_argument("--id", help="Building ID.")
    ps.add_argument("--label", help="Display label.")
    ps.add_argument("--size", nargs=2, type=float, metavar=("W", "D"), help="Footprint [width, depth] in metres.")
    ps.add_argument("--stories", type=int, help="Number of stories.")
    ps.add_argument("--story-height", type=float, help="Floor-to-floor height in metres.")
    ps.add_argument("--roof-style", choices=["flat", "gable_sea", "hip_sea"], help="Roof style.")
    ps.add_argument("--veranda-depth", type=float, help="Front veranda depth in metres.")
    ps.add_argument("--balcony-access", choices=["sliding_door", "hinged_door", "window", "none"], help="Upper-floor balcony access style.")
    ps.add_argument("--balcony-depth", type=float, help="Upper-floor balcony depth in metres.")
    ps.add_argument("--balcony-railing-height", type=float, help="Balcony railing height in metres (default 1.02).")
    ps.add_argument("--room-density", help="Room density ('low'|'medium'|'high' or float 0.5..1.5).")
    ps.add_argument("--window-density", type=float, help="Window density multiplier (0.35..2.0).")
    ps.add_argument("--seed", type=int, help="Deterministic SAT solver seed.")
    ps.add_argument("--save-blend", action="store_true", help="Mark IR for .blend output.")
    ps.add_argument("-o", "--out", required=True, help="Output IR / plan JSON file path.")
    ps.set_defaults(func=_cmd_solve)

    # validate
    pv = sub.add_parser("validate", help="Strictly validate Building IR JSON file(s).")
    pv.add_argument("ir_files", nargs="+", help="Path(s) to IR / plan JSON files.")
    pv.set_defaults(func=_cmd_validate)

    # patch
    pp = sub.add_parser("patch", help="Apply a declarative JSON patch to a Building IR and re-validate.")
    pp.add_argument("ir", help="Path to existing IR JSON file.")
    g = pp.add_mutually_exclusive_group(required=True)
    g.add_argument("--patch", help="Path to patch JSON file.")
    g.add_argument("--patch-json", help="Inline JSON patch string.")
    pp.add_argument("-o", "--out", help="Output path (defaults to overwriting input IR).")
    pp.add_argument("--no-strict", action="store_true", help="Allow saving even if validation fails.")
    pp.set_defaults(func=_cmd_patch)

    # bake
    pb = sub.add_parser("bake", help="Batch-compile one or more Building IR files in Blender 5.1+.")
    pb.add_argument("ir_files", nargs="+", help="Path(s) to IR / plan JSON files.")
    pb.add_argument("--out-dir", help="Optional output root directory (creates <out-dir>/<id>/).")
    pb.add_argument("--save-blend", action="store_true", help="Also save editable <id>.blend files.")
    pb.add_argument("--bake-gi", action="store_true", help="Bake Cycles denoised GI + contact AO onto UV2.")
    pb.add_argument("--gi-samples", type=int, default=24, help="Cycles samples per pixel (default 24).")
    pb.add_argument("--gi-res", type=int, default=None, help="Override GI/AO lightmap texture resolution.")
    pb.add_argument("--blender", help="Path to Blender executable.")
    pb.set_defaults(func=_cmd_bake)

    # bake-kit
    pk = sub.add_parser("bake-kit", help="Solve, validate, and bake the Cambodia x Thailand architectural kit.")
    pk.add_argument("-o", "--out-dir", required=True, help="Output root directory (creates <out-dir>/<id>/).")
    pk.add_argument("--only", nargs="+", help="Optional subset of kit building IDs to bake.")
    pk.add_argument("--save-blend", action="store_true", help="Save .blend files for ALL kit buildings.")
    pk.add_argument("--save-blend-ids", nargs="+", help="Additional kit IDs to save .blend files for.")
    pk.add_argument("--bake-gi", action="store_true", default=True, help="Bake Cycles GI + AO onto UV2 (default enabled).")
    pk.add_argument("--no-bake-gi", action="store_true", help="Skip Cycles GI + AO bake for fast dry runs.")
    pk.add_argument("--gi-samples", type=int, default=24, help="Cycles samples per pixel (default 24).")
    pk.add_argument("--gi-res", type=int, default=None, help="Override GI/AO lightmap texture resolution.")
    pk.add_argument("--blender", help="Path to Blender executable.")
    pk.set_defaults(func=_cmd_bake_kit)

    return p


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    return int(args.func(args))


if __name__ == "__main__":
    raise SystemExit(main())
