"""Headless Blender 5.1.2 BMesh architectural compiler for Building Forge.

Can be imported from normal Python (for `find_blender_executable` & `compile_batch_with_blender`)
AND executed directly inside Blender via:
    blender --background --python blender_compiler.py -- --manifest manifest.json
or:
    blender --background --python blender_compiler.py -- --ir plan.json --out-dir out/ --save-blend

Coordinate convention:
- Building IR / Godot space: +X right, +Y up, +Z front entrance.
- Blender space: bx = gx, by = -gz, bz = gy.
- Exported glTF (`export_yup=True`): gltf_x = bx = gx, gltf_y = bz = gy, gltf_z = -by = gz.
"""

from __future__ import annotations

import argparse
import json
import math
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

DEFAULT_BLENDER_PATHS = [
    r"C:\Program Files\Blender Foundation\Blender 5.1\blender.exe",
    r"C:\Program Files\Blender Foundation\Blender 5.0\blender.exe",
    r"C:\Program Files\Blender Foundation\Blender 4.3\blender.exe",
    r"C:\Program Files\Blender Foundation\Blender 4.2\blender.exe",
]


def find_blender_executable(explicit: str | None = None) -> str:
    """Locate the Blender 5.1+ executable on Windows/Linux/macOS."""
    if explicit:
        p = Path(explicit)
        if p.is_file():
            return str(p)
        raise FileNotFoundError(f"Specified Blender executable not found: {explicit}")
    env_path = os.environ.get("BLENDER_EXECUTABLE") or os.environ.get("BLENDER_BIN")
    if env_path and Path(env_path).is_file():
        return env_path
    for candidate in DEFAULT_BLENDER_PATHS:
        if Path(candidate).is_file():
            return candidate
    found = shutil.which("blender")
    if found:
        return found
    raise FileNotFoundError(
        "Blender executable not found. Pass --blender or set BLENDER_EXECUTABLE."
    )


def compile_batch_with_blender(
    jobs: list[dict[str, Any]],
    *,
    blender_exe: str | None = None,
    timeout: int = 900,
) -> dict[str, Any]:
    """Compile one or many Building IR JSON files in a SINGLE headless Blender invocation.

    Each job dict must contain:
      - `ir_path`: path to IR / plan JSON file
      - `out_dir`: output directory for `<id>_shell.glb`, `<id>_fitout.glb`, optional `<id>.blend`
      - `save_blend`: optional bool (overrides IR assets.blend if set)
    """
    exe = find_blender_executable(blender_exe)
    script_path = str(Path(__file__).resolve())
    with tempfile.NamedTemporaryFile(
        mode="w", suffix="_forge_manifest.json", delete=False, encoding="utf-8"
    ) as tf:
        manifest_path = tf.name
        report_path = manifest_path.replace(".json", "_report.json")
        json.dump({"jobs": jobs, "report_path": report_path}, tf, indent=2)

    try:
        cmd = [exe, "--background", "--factory-startup", "--python", script_path, "--", "--manifest", manifest_path]
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        if proc.returncode != 0:
            raise RuntimeError(
                f"Blender batch compilation failed (exit {proc.returncode}):\n"
                f"STDOUT:\n{proc.stdout[-2500:]}\nSTDERR:\n{proc.stderr[-2500:]}"
            )
        if not Path(report_path).is_file():
            raise RuntimeError(
                f"Blender finished without writing report {report_path}.\n"
                f"STDOUT:\n{proc.stdout[-2500:]}\nSTDERR:\n{proc.stderr[-2500:]}"
            )
        report = json.loads(Path(report_path).read_text(encoding="utf-8"))
        return report
    finally:
        for tmp in (manifest_path, report_path):
            try:
                Path(tmp).unlink(missing_ok=True)
            except OSError:
                pass


# ---------------------------------------------------------------------------
# Blender-side BMesh geometry compiler (executed inside Blender's Python)
# ---------------------------------------------------------------------------

def _hex_to_linear_rgba(hex_color: str, alpha: float = 1.0) -> tuple[float, float, float, float]:
    h = hex_color.strip().lstrip("#")
    if len(h) == 3:
        h = "".join(c * 2 for c in h)
    r = int(h[0:2], 16) / 255.0
    g = int(h[2:4], 16) / 255.0
    b = int(h[4:6], 16) / 255.0

    def _srgb_to_linear(c: float) -> float:
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4

    return (_srgb_to_linear(r), _srgb_to_linear(g), _srgb_to_linear(b), float(alpha))


def _g2b(gx: float, gy: float, gz: float) -> tuple[float, float, float]:
    """Convert Godot/IR metric point (+X right, +Y up, +Z front) to Blender (+X right, +Y back, +Z up)."""
    return (float(gx), -float(gz), float(gy))


def _subtract_intervals(start: float, end: float, holes: list[tuple[float, float]]) -> list[tuple[float, float]]:
    """Subtract 1D intervals from [start, end], returning remaining positive-length spans."""
    if end <= start + 1e-4:
        return []
    spans = [(start, end)]
    for h0, h1 in sorted(holes):
        nxt: list[tuple[float, float]] = []
        for s0, s1 in spans:
            if h1 <= s0 + 1e-4 or h0 >= s1 - 1e-4:
                nxt.append((s0, s1))
            else:
                if h0 > s0 + 0.01:
                    nxt.append((s0, h0))
                if h1 < s1 - 0.01:
                    nxt.append((h1, s1))
        spans = nxt
    return spans


def _subtract_rect_2d(
    r: tuple[float, float, float, float],
    hole: tuple[float, float, float, float],
) -> list[tuple[float, float, float, float]]:
    """Subtract 2D rect (x, z, w, d) hole from r."""
    rx, rz, rw, rd = r
    hx, hz, hw, hd = hole
    ix0 = max(rx, hx)
    iz0 = max(rz, hz)
    ix1 = min(rx + rw, hx + hw)
    iz1 = min(rz + rd, hz + hd)
    if ix1 - ix0 <= 0.001 or iz1 - iz0 <= 0.001:
        return [r]
    out: list[tuple[float, float, float, float]] = []
    if iz0 > rz + 0.001:
        out.append((rx, rz, rw, iz0 - rz))
    if iz1 < rz + rd - 0.001:
        out.append((rx, iz1, rw, (rz + rd) - iz1))
    if ix0 > rx + 0.001:
        out.append((rx, iz0, ix0 - rx, iz1 - iz0))
    if ix1 < rx + rw - 0.001:
        out.append((ix1, iz0, (rx + rw) - ix1, iz1 - iz0))
    return out


def _wall_segments_for_floor(ir: dict[str, Any], floor_index: int) -> list[tuple[float, float, float, float]]:
    """Return solid interior wall (x, z, w, d) segments split around doorways and stairs."""
    floors = ir.get("floors", [])
    if floor_index < 0 or floor_index >= len(floors):
        return []
    part_t = float(ir.get("partition_thickness", 0.16))
    segs: list[tuple[float, float, float, float]] = []
    for w in floors[floor_index].get("walls", []):
        axis = w["axis"]
        line = float(w["line"])
        w_start = float(w["start"])
        w_end = float(w["end"])
        thick = float(w.get("thickness", part_t))
        holes = [
            (float(o["at"]) - float(o["width"]) * 0.5, float(o["at"]) + float(o["width"]) * 0.5)
            for o in w.get("openings", [])
        ]
        for s0, s1 in _subtract_intervals(w_start, w_end, holes):
            if axis == "x":
                segs.append((s0, line - thick * 0.5, s1 - s0, thick))
            else:
                segs.append((line - thick * 0.5, s0, thick, s1 - s0))

    for st in ir.get("stairs", []):
        sr = st["rect"]
        pad = 0.05
        hole = (sr["x"] - pad, sr["z"] - pad, sr["w"] + 2 * pad, sr["d"] + 2 * pad)
        nxt: list[tuple[float, float, float, float]] = []
        for seg in segs:
            nxt.extend(_subtract_rect_2d(seg, hole))
        segs = nxt
    return segs


def _run_blender_compile() -> None:
    import bmesh  # type: ignore
    import bpy  # type: ignore
    from mathutils import Matrix, Vector  # type: ignore

    class BMeshBuilder:
        """Multi-material BMesh builder with box-projected world-space UVs (1 UV unit = 1m)."""

        def __init__(self, name: str, materials_spec: dict[str, dict[str, Any]]) -> None:
            self.name = name
            self.bm = bmesh.new()
            self.materials_spec = materials_spec
            self.mat_index: dict[str, int] = {}
            self.mat_list: list[Any] = []

        def get_mat_idx(self, mat_key: str, override_hex: str | None = None) -> int:
            cache_key = f"{mat_key}:{override_hex}" if override_hex else mat_key
            if cache_key in self.mat_index:
                return self.mat_index[cache_key]
            spec = dict(self.materials_spec.get(mat_key, {"color": "#c8c0b0", "roughness": 0.85, "metallic": 0.0}))
            if override_hex:
                spec["color"] = override_hex
            mat_name = f"Mat_{cache_key.replace('#', '')}"
            mat = bpy.data.materials.get(mat_name)
            if mat is None:
                mat = bpy.data.materials.new(name=mat_name)
                mat.use_nodes = True
                bsdf = mat.node_tree.nodes.get("Principled BSDF")
                if bsdf is not None:
                    alpha = float(spec.get("alpha", 1.0))
                    bsdf.inputs["Base Color"].default_value = _hex_to_linear_rgba(spec["color"], 1.0)
                    bsdf.inputs["Roughness"].default_value = float(spec.get("roughness", 0.85))
                    bsdf.inputs["Metallic"].default_value = float(spec.get("metallic", 0.0))
                    if alpha < 0.99:
                        bsdf.inputs["Alpha"].default_value = alpha
                        if hasattr(mat, "surface_render_method"):
                            mat.surface_render_method = "BLENDED"
                        elif hasattr(mat, "blend_method"):
                            mat.blend_method = "BLEND"
                    emit = float(spec.get("emission_strength", 0.0))
                    if emit > 0.0:
                        bsdf.inputs["Emission Color"].default_value = _hex_to_linear_rgba(spec["color"], 1.0)
                        bsdf.inputs["Emission Strength"].default_value = emit
            idx = len(self.mat_list)
            self.mat_list.append(mat)
            self.mat_index[cache_key] = idx
            return idx

        def add_box(
            self,
            x0: float,
            x1: float,
            y0: float,
            y1: float,
            z0: float,
            z1: float,
            mat_key: str = "exterior",
            *,
            override_hex: str | None = None,
            bevel: float = 0.0,
            yaw: float = 0.0,
        ) -> None:
            """Add a box specified in Godot/IR coordinates (x, y_up, z_front)."""
            sx, sy, sz = x1 - x0, y1 - y0, z1 - z0
            if sx <= 1e-4 or sy <= 1e-4 or sz <= 1e-4:
                return
            cx, cy, cz = (x0 + x1) * 0.5, (y0 + y1) * 0.5, (z0 + z1) * 0.5
            bx, by, bz = _g2b(cx, cy, cz)
            # In Blender: width=sx along X, depth=sz along Y, height=sy along Z
            mat = Matrix.Translation((bx, by, bz)) @ Matrix.Rotation(-yaw, 4, "Z") @ Matrix.Diagonal((sx, sz, sy, 1.0))
            ret = bmesh.ops.create_cube(self.bm, size=1.0, matrix=mat)
            verts = ret["verts"]
            vset = set(verts)
            faces = [f for f in self.bm.faces if all(v in vset for v in f.verts)]
            midx = self.get_mat_idx(mat_key, override_hex)
            for f in faces:
                f.material_index = midx

            if bevel > 0.0:
                max_b = min(sx, sy, sz) * 0.28
                b_amt = min(bevel, max_b)
                if b_amt > 0.002:
                    edges = list({e for f in faces for e in f.edges})
                    res = bmesh.ops.bevel(
                        self.bm,
                        geom=edges,
                        offset=b_amt,
                        segments=1,
                        affect="EDGES",
                        clamp_overlap=True,
                    )
                    for nf in res.get("faces", []):
                        nf.material_index = midx

        def add_recipe_part(
            self,
            part: dict[str, Any],
            origin: tuple[float, float, float],
            yaw: float,
            mat_key: str,
        ) -> None:
            sx, sy, sz = part["dims"]
            translate = Matrix.Translation(_g2b(*origin))
            rotate = Matrix.Rotation(yaw, 4, "Z")
            offset = Matrix.Translation(_g2b(*part["pos"]))
            tilt = Matrix.Rotation(math.radians(part.get("rotX", 0.0)), 4, "X")
            scale = Matrix.Diagonal((sx, sz, sy, 1.0))
            transform = translate @ rotate @ offset @ tilt @ scale
            cylinder = part["shape"] == "cylinder"
            if cylinder:
                ret = bmesh.ops.create_cone(self.bm, cap_ends=True, cap_tris=False, segments=16,
                                            radius1=0.5, radius2=0.5, depth=1.0, matrix=transform)
            else:
                ret = bmesh.ops.create_cube(self.bm, size=1.0, matrix=transform)
            material = self.get_mat_idx(mat_key)
            for face in {face for vertex in ret["verts"] for face in vertex.link_faces}:
                face.material_index = material
                if cylinder and len(face.verts) == 4:
                    face.smooth = True

        def add_rect_slab(
            self,
            rect: dict[str, float] | tuple[float, float, float, float],
            y0: float,
            y1: float,
            mat_key: str = "exterior",
            *,
            override_hex: str | None = None,
            bevel: float = 0.0,
        ) -> None:
            if isinstance(rect, dict):
                x0, z0, w, d = float(rect["x"]), float(rect["z"]), float(rect["w"]), float(rect["d"])
            else:
                x0, z0, w, d = rect
            self.add_box(x0, x0 + w, y0, y1, z0, z0 + d, mat_key, override_hex=override_hex, bevel=bevel)

        def add_sloped_box(
            self,
            center_g: tuple[float, float, float],
            size_g: tuple[float, float, float],
            rot_x_rad: float,
            mat_key: str = "railing",
            *,
            override_hex: str | None = None,
        ) -> None:
            """Add a box rotated around X axis (in Blender +X right, so +rot_x rises along +by / -gz)."""
            sx, sy, sz = size_g
            if sx <= 1e-4 or sy <= 1e-4 or sz <= 1e-4:
                return
            bx, by, bz = _g2b(*center_g)
            mat = (
                Matrix.Translation((bx, by, bz))
                @ Matrix.Rotation(rot_x_rad, 4, "X")
                @ Matrix.Diagonal((sx, sz, sy, 1.0))
            )
            ret = bmesh.ops.create_cube(self.bm, size=1.0, matrix=mat)
            vset = set(ret["verts"])
            midx = self.get_mat_idx(mat_key, override_hex)
            for f in self.bm.faces:
                if all(v in vset for v in f.verts):
                    f.material_index = midx

        def add_prism_gable(
            self,
            x0: float,
            x1: float,
            z0: float,
            z1: float,
            y_base: float,
            y_peak: float,
            ridge_along_x: bool,
            mat_roof: str = "roof",
            mat_gable: str = "exterior",
        ) -> None:
            """Add a true pitched gable roof prism (solid manifold with overhang)."""
            mid_x = (x0 + x1) * 0.5
            mid_z = (z0 + z1) * 0.5
            r_idx = self.get_mat_idx(mat_roof)
            g_idx = self.get_mat_idx(mat_gable)

            if ridge_along_x:
                pts = [
                    _g2b(x0, y_base, z0),  # 0 back-left
                    _g2b(x1, y_base, z0),  # 1 back-right
                    _g2b(x1, y_base, z1),  # 2 front-right
                    _g2b(x0, y_base, z1),  # 3 front-left
                    _g2b(x0, y_peak, mid_z),  # 4 left ridge
                    _g2b(x1, y_peak, mid_z),  # 5 right ridge
                ]
                verts = [self.bm.verts.new(p) for p in pts]
                face_defs = [
                    ((0, 3, 2, 1), r_idx),  # bottom soffit
                    ((0, 1, 5, 4), r_idx),  # back slope
                    ((2, 3, 4, 5), r_idx),  # front slope
                    ((0, 4, 3), g_idx),     # left gable triangle
                    ((1, 2, 5), g_idx),     # right gable triangle
                ]
            else:
                pts = [
                    _g2b(x0, y_base, z0),  # 0 back-left
                    _g2b(x1, y_base, z0),  # 1 back-right
                    _g2b(x1, y_base, z1),  # 2 front-right
                    _g2b(x0, y_base, z1),  # 3 front-left
                    _g2b(mid_x, y_peak, z0),  # 4 back ridge
                    _g2b(mid_x, y_peak, z1),  # 5 front ridge
                ]
                verts = [self.bm.verts.new(p) for p in pts]
                face_defs = [
                    ((0, 3, 2, 1), r_idx),  # bottom soffit
                    ((0, 4, 5, 3), r_idx),  # left slope
                    ((1, 2, 5, 4), r_idx),  # right slope
                    ((0, 1, 4), g_idx),     # back gable triangle
                    ((3, 5, 2), g_idx),     # front gable triangle
                ]
            for idxs, mi in face_defs:
                f = self.bm.faces.new([verts[i] for i in idxs])
                f.material_index = mi

        def add_frustum_hip(
            self,
            x0: float,
            x1: float,
            z0: float,
            z1: float,
            y0: float,
            y1: float,
            inset_x: float,
            inset_z: float,
            mat_key: str = "roof",
        ) -> None:
            """Add a 4-slope hipped roof frustum (trapezoidal pyramid / hip tier)."""
            tx0 = min((x0 + x1) * 0.5 - 0.04, x0 + inset_x)
            tx1 = max((x0 + x1) * 0.5 + 0.04, x1 - inset_x)
            tz0 = min((z0 + z1) * 0.5 - 0.04, z0 + inset_z)
            tz1 = max((z0 + z1) * 0.5 + 0.04, z1 - inset_z)

            pts = [
                _g2b(x0, y0, z0),
                _g2b(x1, y0, z0),
                _g2b(x1, y0, z1),
                _g2b(x0, y0, z1),
                _g2b(tx0, y1, tz0),
                _g2b(tx1, y1, tz0),
                _g2b(tx1, y1, tz1),
                _g2b(tx0, y1, tz1),
            ]
            verts = [self.bm.verts.new(p) for p in pts]
            mi = self.get_mat_idx(mat_key)
            for idxs in (
                (0, 3, 2, 1),
                (4, 5, 6, 7),
                (0, 1, 5, 4),
                (1, 2, 6, 5),
                (2, 3, 7, 6),
                (3, 0, 4, 7),
            ):
                f = self.bm.faces.new([verts[i] for i in idxs])
                f.material_index = mi

        def finalize(self, collection: Any, *, attach_materials: bool = True, generate_uvs: bool = True) -> Any:
            if len(self.bm.verts) == 0:
                self.bm.free()
                return None
            if not attach_materials:
                for face in self.bm.faces:
                    face.material_index = 0
            bmesh.ops.recalc_face_normals(self.bm, faces=self.bm.faces)
            if generate_uvs:
                uv_layer = self.bm.loops.layers.uv.verify()
                for face in self.bm.faces:
                    n = face.normal
                    ax, ay, az = abs(n.x), abs(n.y), abs(n.z)
                    for loop in face.loops:
                        co = loop.vert.co
                        if az >= ax and az >= ay:
                            # Horizontal face (floor/roof): project X, Y
                            u, v = co.x, co.y
                        elif ax >= ay and ax >= az:
                            # Facing +/-X wall: project Y, Z
                            u, v = co.y, co.z
                        else:
                            # Facing +/-Y wall: project X, Z
                            u, v = co.x, co.z
                        loop[uv_layer].uv = (u, v)

            mesh = bpy.data.meshes.new(self.name)
            self.bm.to_mesh(mesh)
            self.bm.free()
            mesh.update()

            if attach_materials:
                for mat in self.mat_list:
                    mesh.materials.append(mat)

            obj = bpy.data.objects.new(self.name, mesh)
            collection.objects.link(obj)
            return obj

    def _emit_exterior_wall_with_openings(
        vis: BMeshBuilder,
        col: BMeshBuilder,
        *,
        axis: str,
        line: float,
        start: float,
        end: float,
        thick: float,
        y0: float,
        y1: float,
        openings: list[dict[str, float]],
        mat_key: str = "exterior",
        collide_windows: bool = True,
    ) -> None:
        """Emit clean wall piers, sills, and headers around real window & doorway cutouts.

        Each opening dict has: `at`, `width`, `bottom`, `top`, `kind` ('door' | 'window').
        """
        sorted_ops = sorted(openings, key=lambda o: float(o["at"]))
        cursor = start

        def _box_span(s0: float, s1: float, by0: float, by1: float, add_col: bool) -> None:
            if s1 <= s0 + 0.005 or by1 <= by0 + 0.005:
                return
            if axis == "x":
                vis.add_box(s0, s1, by0, by1, line - thick * 0.5, line + thick * 0.5, mat_key)
                if add_col:
                    col.add_box(s0, s1, by0, by1, line - thick * 0.5, line + thick * 0.5, mat_key)
            else:
                vis.add_box(line - thick * 0.5, line + thick * 0.5, by0, by1, s0, s1, mat_key)
                if add_col:
                    col.add_box(line - thick * 0.5, line + thick * 0.5, by0, by1, s0, s1, mat_key)

        for op in sorted_ops:
            o0 = max(start, float(op["at"]) - float(op["width"]) * 0.5)
            o1 = min(end, float(op["at"]) + float(op["width"]) * 0.5)
            ob = max(y0, float(op["bottom"]))
            ot = min(y1, float(op["top"]))
            if o1 <= o0 + 0.01:
                continue
            # Full-height pier before opening
            if o0 > cursor + 0.005:
                _box_span(cursor, o0, y0, y1, True)
            # Sill below opening
            if ob > y0 + 0.005:
                _box_span(o0, o1, y0, ob, True)
            # Lintel header above opening
            if y1 > ot + 0.005:
                _box_span(o0, o1, ot, y1, True)
            # For windows, keep exterior collider solid so players cannot walk out upper windows
            if op.get("kind") == "window" and collide_windows:
                if axis == "x":
                    col.add_box(o0, o1, ob, ot, line - thick * 0.5, line + thick * 0.5, mat_key)
                else:
                    col.add_box(line - thick * 0.5, line + thick * 0.5, ob, ot, o0, o1, mat_key)
            cursor = max(cursor, o1)

        if end > cursor + 0.005:
            _box_span(cursor, end, y0, y1, True)

    def _emit_window_assembly(
        vis: BMeshBuilder,
        glass: BMeshBuilder,
        win: dict[str, Any],
        wall_t: float,
    ) -> None:
        axis = win["axis"]
        line = float(win["line"])
        at = float(win["at"])
        w = float(win["width"])
        wb = float(win["bottom"])
        wt = float(win["top"])
        is_transom = (str(win.get("style", "standard")) == "transom") or (w <= 0.80 and (wt - wb) <= 0.70)
        half_w = w * 0.5
        sill_h = 0.055 if is_transom else 0.065
        frame_t = 0.045 if is_transom else 0.055
        sill_over = wall_t * 0.5 + (0.04 if is_transom else 0.055)

        if axis == "x":
            # Beveled exterior/interior sill & lintel trim
            vis.add_box(at - half_w - 0.04, at + half_w + 0.04, wb - sill_h, wb, line - sill_over, line + sill_over, "trim", bevel=0.01)
            vis.add_box(at - half_w - 0.04, at + half_w + 0.04, wt, wt + sill_h, line - sill_over, line + sill_over, "trim", bevel=0.01)
            # Wooden window frame jambs (+ mullion & transom bar for full-size windows)
            vis.add_box(at - half_w, at - half_w + frame_t, wb, wt, line - 0.05, line + 0.05, "wood_frame")
            vis.add_box(at + half_w - frame_t, at + half_w, wb, wt, line - 0.05, line + 0.05, "wood_frame")
            if not is_transom:
                vis.add_box(at - 0.02, at + 0.02, wb, wt, line - 0.035, line + 0.035, "wood_frame")
                vis.add_box(at - half_w + frame_t, at + half_w - frame_t, wb + (wt - wb) * 0.68, wb + (wt - wb) * 0.68 + 0.035, line - 0.035, line + 0.035, "wood_frame")
            # Glass pane
            glass.add_box(at - half_w + frame_t, at + half_w - frame_t, wb + 0.01, wt - 0.01, line - 0.015, line + 0.015, "glass")
        else:
            vis.add_box(line - sill_over, line + sill_over, wb - sill_h, wb, at - half_w - 0.04, at + half_w + 0.04, "trim", bevel=0.01)
            vis.add_box(line - sill_over, line + sill_over, wt, wt + sill_h, at - half_w - 0.04, at + half_w + 0.04, "trim", bevel=0.01)
            vis.add_box(line - 0.05, line + 0.05, wb, wt, at - half_w, at - half_w + frame_t, "wood_frame")
            vis.add_box(line - 0.05, line + 0.05, wb, wt, at + half_w - frame_t, at + half_w, "wood_frame")
            if not is_transom:
                vis.add_box(line - 0.035, line + 0.035, wb, wt, at - 0.02, at + 0.02, "wood_frame")
            glass.add_box(line - 0.015, line + 0.015, wb + 0.01, wt - 0.01, at - half_w + frame_t, at + half_w - frame_t, "glass")

    def _emit_framed_print(vis: BMeshBuilder, cx: float, cy: float, wall_z: float, w: float, h: float, ink: str) -> None:
        x0, x1, y0, y1 = cx - w / 2, cx + w / 2, cy - h / 2, cy + h / 2
        vis.add_box(x0, x1, y0, y1, wall_z + 0.002, wall_z + 0.034, "wood_frame", bevel=0.008)
        vis.add_box(x0 + 0.025, x1 - 0.025, y0 + 0.025, y1 - 0.025, wall_z + 0.032, wall_z + 0.036, "furn_linen")
        # Overlapping paper bands form an abstract river-bank print.
        for i, color in enumerate(("#d1a671", ink, "#546964", "#344b4a")):
            x = x0 + w * (0.12 + 0.12 * i)
            y = y1 - h * (0.24 + 0.16 * i)
            z = wall_z + 0.037 + 0.001 * i
            vis.add_box(x, min(x + w * 0.56, x1 - w * 0.09), y - h * 0.135, y, z, z + 0.002,
                        "furn_linen", override_hex=color)

    def _emit_detailed_fixture(vis: BMeshBuilder, col: BMeshBuilder, fx: dict[str, Any], interactive_lighting: bool = False,
                               upholstered: bool = False) -> None:
        cx, cy, cz = (float(v) for v in fx["center"])
        sx, sy, sz = (float(v) for v in fx["size"])
        role = str(fx.get("role", "custom"))
        kind = str(fx.get("kind", ""))
        facing = str(fx.get("facing", "+z"))
        hex_col = str(fx.get("color", "#a08c70"))
        x0, x1 = cx - sx * 0.5, cx + sx * 0.5
        y0, y1 = cy - sy * 0.5, cy + sy * 0.5
        z0, z1 = cz - sz * 0.5, cz + sz * 0.5

        if kind in ("bed_king", "bed_twin") or (not kind and role in ("guest", "unit", "bedroom")):
            # Multi-part bed: wooden base + cream mattress + tall oak headboard + crisp white pillow(s) + foot throw
            mat_top = y0 + min(0.54, sy * 0.60)
            base_top = y0 + min(0.24, sy * 0.28)
            hb_top = y1
            hb_t = 0.11
            accent = fx.get("accent")
            # Headboard sits at the back edge opposite `facing`
            head_at_z1 = (facing == "-z")
            vis.add_box(x0, x1, y0, base_top, z0, z1, "furn_wood")
            if head_at_z1:
                vis.add_box(x0 + 0.03, x1 - 0.03, base_top, mat_top, z0 + 0.03, z1 - hb_t, "furn_linen", bevel=0.015)
                vis.add_box(x0, x1, y0, hb_top, z1 - hb_t, z1, "furn_headboard", bevel=0.01)
                # Accent foot runner blanket
                vis.add_box(x0 + 0.02, x1 - 0.02, mat_top - 0.02, mat_top + 0.02, z0 + 0.03, z0 + sz * 0.28, "furn_sofa", override_hex=accent)
                # White pillow(s)
                pz0, pz1 = z1 - hb_t - 0.40, z1 - hb_t - 0.05
            else:
                vis.add_box(x0 + 0.03, x1 - 0.03, base_top, mat_top, z0 + hb_t, z1 - 0.03, "furn_linen", bevel=0.015)
                vis.add_box(x0, x1, y0, hb_top, z0, z0 + hb_t, "furn_headboard", bevel=0.01)
                vis.add_box(x0 + 0.02, x1 - 0.02, mat_top - 0.02, mat_top + 0.02, z1 - sz * 0.28, z1 - 0.03, "furn_sofa", override_hex=accent)
                pz0, pz1 = z0 + hb_t + 0.05, z0 + hb_t + 0.40
            if kind == "bed_king" and sx >= 1.35:
                mid = (x0 + x1) * 0.5
                vis.add_box(x0 + 0.09, mid - 0.04, mat_top, mat_top + 0.10, pz0, pz1, "furn_pillow", bevel=0.012)
                vis.add_box(mid + 0.04, x1 - 0.09, mat_top, mat_top + 0.10, pz0, pz1, "furn_pillow", bevel=0.012)
            else:
                vis.add_box(x0 + 0.09, x1 - 0.09, mat_top, mat_top + 0.10, pz0, pz1, "furn_pillow", bevel=0.012)
            if accent:
                band = z0 + 0.12 if head_at_z1 else z1 - 0.12
                vis.add_box(x0 + 0.025, x1 - 0.025, mat_top + 0.019, mat_top + 0.027, band - 0.012, band + 0.012,
                            "furn_linen", override_hex="#d5b27a")
                face = z1 - hb_t if head_at_z1 else z0 + hb_t
                vis.add_box(x0 + 0.055, x1 - 0.055, mat_top + 0.035, hb_top - 0.05, face - 0.022, face + 0.022,
                            "furn_sofa", override_hex=accent, bevel=0.018)
            if "art_wall_z" in fx:
                _emit_framed_print(vis, cx, y0 + 1.54, fx["art_wall_z"], min(sx * 0.84, 1.28), 0.48, accent)
        elif kind == "nightstand":
            # Compact oak bedside cabinet + drawer face + tiny bedside lamp
            vis.add_box(x0, x1, y0, y1 - 0.04, z0, z1, "furn_wood")
            vis.add_box(x0 - 0.01, x1 + 0.01, y1 - 0.04, y1, z0 - 0.01, z1 + 0.01, "furn_headboard")
            if not interactive_lighting:
                vis.add_box(cx - 0.05, cx + 0.05, y1, y1 + 0.12, cz - 0.05, cz + 0.05, "railing")
                vis.add_box(cx - 0.09, cx + 0.09, y1 + 0.12, y1 + 0.25, cz - 0.09, cz + 0.09, "light_fixture")
        elif kind == "wardrobe":
            # Tall warm oak wardrobe with plinth, body, crown & double-door trim
            vis.add_box(x0 + 0.02, x1 - 0.02, y0, y0 + 0.08, z0 + 0.02, z1 - 0.02, "wood_frame")
            vis.add_box(x0, x1, y0 + 0.08, y1 - 0.05, z0, z1, "furn_wood")
            vis.add_box(x0 - 0.01, x1 + 0.01, y1 - 0.05, y1, z0 - 0.01, z1 + 0.01, "furn_headboard")
        elif kind == "sofa":
            # Sage upholstered sofa: seat base + tall backrest + side armrests
            seat_h = y0 + 0.42
            back_t = 0.18
            arm_w = 0.14
            upholstery = hex_col if upholstered else None
            vis.add_box(x0, x1, y0, seat_h, z0, z1, "furn_sofa", override_hex=upholstery, bevel=0.015)
            if facing == "-z":
                vis.add_box(x0, x1, seat_h, y1, z1 - back_t, z1, "furn_sofa", override_hex=upholstery, bevel=0.015)
            else:
                vis.add_box(x0, x1, seat_h, y1, z0, z0 + back_t, "furn_sofa", override_hex=upholstery, bevel=0.015)
            vis.add_box(x0, x0 + arm_w, seat_h, y0 + 0.60, z0, z1, "furn_sofa", override_hex=upholstery, bevel=0.01)
            vis.add_box(x1 - arm_w, x1, seat_h, y0 + 0.60, z0, z1, "furn_sofa", override_hex=upholstery, bevel=0.01)
            if upholstered and sx >= 1.50:
                pillow_z = z1 - 0.28 if facing == "-z" else z0 + 0.28
                for x, cloth in ((x0 + 0.33, "#d8b781"), (x1 - 0.34, "#c78161")):
                    vis.add_box(x - 0.16, x + 0.16, seat_h + 0.01, seat_h + 0.26, pillow_z - 0.095, pillow_z + 0.095,
                                "furn_linen", override_hex=cloth, bevel=0.045)
        elif kind == "coffee_table":
            top_t = 0.05
            vis.add_box(x0, x1, y1 - top_t, y1, z0, z1, "furn_wood_light", bevel=0.01)
            for lx in (x0 + 0.04, x1 - 0.09):
                for lz in (z0 + 0.04, z1 - 0.09):
                    vis.add_box(lx, lx + 0.05, y0, y1 - top_t, lz, lz + 0.05, "railing")
        elif kind == "desk_workstation":
            # Desk + legs + upright monitor + tucked office chair strictly inside [x0..x1, z0..z1]
            desk_h = y0 + 0.74
            top_t = 0.05
            if facing in ("+z", "-z"):
                desk_d = min(0.64, sz * 0.58)
                dz0, dz1 = (z0, z0 + desk_d) if facing == "+z" else (z1 - desk_d, z1)
                vis.add_box(x0, x1, desk_h - top_t, desk_h, dz0, dz1, "furn_wood_light", bevel=0.01)
                for lx in (x0 + 0.04, x1 - 0.09):
                    for lz in (dz0 + 0.04, dz1 - 0.09):
                        vis.add_box(lx, lx + 0.05, y0, desk_h - top_t, lz, lz + 0.05, "railing")
                # Monitor
                mz = (dz0 + 0.16) if facing == "+z" else (dz1 - 0.16)
                vis.add_box(cx - 0.06, cx + 0.06, desk_h, desk_h + 0.08, mz - 0.05, mz + 0.05, "railing")
                vis.add_box(cx - 0.24, cx + 0.24, desk_h + 0.08, min(y1, desk_h + 0.36), mz - 0.02, mz + 0.02, "furn_monitor")
                # Tucked teal office chair
                ch_z = (dz1 + 0.22) if facing == "+z" else (dz0 - 0.22)
                ch_z0, ch_z1 = max(z0, ch_z - 0.21), min(z1, ch_z + 0.21)
                if ch_z1 - ch_z0 > 0.24:
                    vis.add_box(cx - 0.22, cx + 0.22, y0 + 0.40, y0 + 0.46, ch_z0, ch_z1, "furn_chair")
                    vis.add_box(cx - 0.04, cx + 0.04, y0, y0 + 0.40, (ch_z0 + ch_z1) * 0.5 - 0.04, (ch_z0 + ch_z1) * 0.5 + 0.04, "railing")
                    bz0, bz1 = (ch_z1 - 0.06, ch_z1) if facing == "+z" else (ch_z0, ch_z0 + 0.06)
                    vis.add_box(cx - 0.21, cx + 0.21, y0 + 0.46, y0 + 0.82, bz0, bz1, "furn_chair")
            else:
                desk_w = min(0.64, sx * 0.58)
                dx0, dx1 = (x0, x0 + desk_w) if facing == "+x" else (x1 - desk_w, x1)
                vis.add_box(dx0, dx1, desk_h - top_t, desk_h, z0, z1, "furn_wood_light", bevel=0.01)
                for lx in (dx0 + 0.04, dx1 - 0.09):
                    for lz in (z0 + 0.04, z1 - 0.09):
                        vis.add_box(lx, lx + 0.05, y0, desk_h - top_t, lz, lz + 0.05, "railing")
                mx = (dx0 + 0.16) if facing == "+x" else (dx1 - 0.16)
                vis.add_box(mx - 0.02, mx + 0.02, desk_h + 0.08, min(y1, desk_h + 0.36), cz - 0.24, cz + 0.24, "furn_monitor")
                ch_x = (dx1 + 0.22) if facing == "+x" else (dx0 - 0.22)
                ch_x0, ch_x1 = max(x0, ch_x - 0.21), min(x1, ch_x + 0.21)
                if ch_x1 - ch_x0 > 0.24:
                    vis.add_box(ch_x0, ch_x1, y0 + 0.40, y0 + 0.46, cz - 0.22, cz + 0.22, "furn_chair")
                    vis.add_box((ch_x0 + ch_x1) * 0.5 - 0.04, (ch_x0 + ch_x1) * 0.5 + 0.04, y0, y0 + 0.40, cz - 0.04, cz + 0.04, "railing")
        elif kind == "conference_table":
            # Large oak conference table + central pedestal + chairs along both long sides
            t_d = min(1.15, sz * 0.56)
            tz0, tz1 = cz - t_d * 0.5, cz + t_d * 0.5
            tab_h = y0 + 0.74
            vis.add_box(x0 + 0.05, x1 - 0.05, tab_h - 0.06, tab_h, tz0, tz1, "furn_wood_light", bevel=0.012)
            vis.add_box(x0 + 0.35, x1 - 0.35, y0, tab_h - 0.06, cz - 0.22, cz + 0.22, "furn_wood")
            n_chairs = max(2, min(5, int((sx - 0.3) / 0.72)))
            for ci in range(n_chairs):
                ch_x = x0 + 0.35 + (sx - 0.70) * (float(ci) / max(1.0, float(n_chairs - 1)))
                for side_z, back_z in ((tz0 - 0.24, tz0 - 0.40), (tz1 + 0.24, tz1 + 0.40)):
                    if z0 <= side_z - 0.16 and side_z + 0.16 <= z1:
                        vis.add_box(ch_x - 0.20, ch_x + 0.20, y0 + 0.40, y0 + 0.46, side_z - 0.18, side_z + 0.18, "furn_chair")
                        vis.add_box(ch_x - 0.04, ch_x + 0.04, y0, y0 + 0.40, side_z - 0.04, side_z + 0.04, "railing")
                        bz0, bz1 = min(back_z, back_z + 0.05), max(back_z, back_z + 0.05)
                        vis.add_box(ch_x - 0.19, ch_x + 0.19, y0 + 0.46, min(y1, y0 + 0.80), max(z0, bz0), min(z1, bz1), "furn_chair")
        elif kind == "reception_counter" or (not kind and role in ("lobby", "retail")):
            # Wood base cabinet + overhanging travertine top + small monitor/register
            vis.add_box(x0 + 0.04, x1 - 0.04, y0, y1 - 0.07, z0 + 0.04, z1 - 0.04, "furn_wood",
                        override_hex=hex_col if upholstered else None)
            vis.add_box(x0, x1, y1 - 0.07, y1, z0, z1, "trim", bevel=0.012)
            vis.add_box(cx - 0.22, cx + 0.22, y1, y1 + 0.24, cz - 0.03, cz + 0.03, "furn_monitor")
            if upholstered:
                panel_color = "#587565" if hex_col == "#365148" else hex_col
                rungs = max(2, int((sx - 0.12) / 0.068))
                for i in range(rungs):
                    x = x0 + 0.06 + (sx - 0.12) * (i + 0.5) / rungs
                    vis.add_box(x - 0.015, x + 0.015, y0 + 0.12, y1 - 0.075, z1 - 0.051, z1 - 0.018,
                                "furn_wood", override_hex=panel_color, bevel=0.004)
                vis.add_box(x0 + 0.04, x1 - 0.04, y0 + 0.09, y0 + 0.12, z0 + 0.04, z1 - 0.016,
                            "railing", override_hex="#b29158")
        elif kind == "bathtub":
            # Crisp porcelain tub shell + recessed aqua basin + chrome faucet
            rim = 0.07
            vis.add_box(x0, x1, y0, y1, z0, z0 + rim, "furn_ceramic")
            vis.add_box(x0, x1, y0, y1, z1 - rim, z1, "furn_ceramic")
            vis.add_box(x0, x0 + rim, y0, y1, z0 + rim, z1 - rim, "furn_ceramic")
            vis.add_box(x1 - rim, x1, y0, y1, z0 + rim, z1 - rim, "furn_ceramic")
            vis.add_box(x0 + rim, x1 - rim, y0, y1 - 0.12, z0 + rim, z1 - rim, "furn_tub")
            vis.add_box(x0 + 0.02, x0 + 0.12, y1, y1 + 0.12, cz - 0.04, cz + 0.04, "railing")
        elif kind == "toilet":
            # Porcelain bowl + rear cistern tank
            vis.add_box(x0 + 0.05, x1 - 0.05, y0, y0 + 0.40, z0 + 0.04, z1 - 0.04, "furn_ceramic", bevel=0.012)
            if facing == "-z":
                vis.add_box(x0 + 0.02, x1 - 0.02, y0 + 0.36, y1, z1 - 0.20, z1, "furn_ceramic")
            else:
                vis.add_box(x0 + 0.02, x1 - 0.02, y0 + 0.36, y1, z0, z0 + 0.20, "furn_ceramic")
        elif kind == "vanity":
            # Stone vanity cabinet + white sink basin + wall mirror panel
            vis.add_box(x0, x1, y0, y1 - 0.06, z0, z1, "furn_vanity")
            vis.add_box(x0 - 0.01, x1 + 0.01, y1 - 0.06, y1, z0 - 0.01, z1 + 0.01, "furn_ceramic")
            vis.add_box(cx - min(0.24, sx * 0.32), cx + min(0.24, sx * 0.32), y1, y1 + 0.03, cz - 0.14, cz + 0.14, "furn_tub")
            mz = z0 + 0.02 if facing == "+z" else z1 - 0.02
            vis.add_box(x0 + 0.06, x1 - 0.06, y1 + 0.12, y1 + 0.80, mz - 0.015, mz + 0.015, "glass")
        elif kind == "retail_shelf":
            # Open 3-tier display shelving unit with stocked display goods
            vis.add_box(x0, x0 + 0.05, y0, y1, z0, z1, "railing")
            vis.add_box(x1 - 0.05, x1, y0, y1, z0, z1, "railing")
            for idx_s, sh_frac in enumerate((0.12, 0.46, 0.78, 0.96)):
                sy_h = y0 + sy * sh_frac
                vis.add_box(x0 + 0.04, x1 - 0.04, sy_h - 0.03, sy_h, z0 + 0.02, z1 - 0.02, "furn_wood_light")
                if idx_s < 3:
                    # Low-poly stocked boxes on shelf
                    b_mat = ("furn_crate", "furn_sofa", "furn_linen")[idx_s % 3]
                    vis.add_box(x0 + 0.14, cx - 0.08, sy_h, sy_h + sy * 0.22, z0 + 0.08, z1 - 0.08, b_mat)
                    vis.add_box(cx + 0.08, x1 - 0.14, sy_h, sy_h + sy * 0.24, z0 + 0.08, z1 - 0.08, "furn_wood")
        elif kind == "stock_crates":
            # Stacked market / stockroom crates
            mid_y = y0 + sy * 0.52
            vis.add_box(x0, cx - 0.03, y0, mid_y, z0, z1, "furn_crate", bevel=0.01)
            vis.add_box(cx + 0.03, x1, y0, mid_y, z0 + 0.04, z1 - 0.04, "furn_wood_light", bevel=0.01)
            vis.add_box(x0 + 0.14, x1 - 0.14, mid_y, y1, z0 + 0.12, z1 - 0.12, "furn_crate", bevel=0.01)
        elif kind == "archive_cabinet":
            vis.add_box(x0, x1, y0, y1 - 0.04, z0, z1, "furn_wood", override_hex=hex_col)
            vis.add_box(x0 - 0.01, x1 + 0.01, y1 - 0.04, y1, z0 - 0.01, z1 + 0.01, "furn_wood_light")
        elif kind == "waiting_bench":
            vis.add_box(x0, x1, y1 - 0.07, y1, z0, z1, "furn_wood_light", bevel=0.01)
            vis.add_box(x0 + 0.08, x0 + 0.16, y0, y1 - 0.07, z0 + 0.05, z1 - 0.05, "railing")
            vis.add_box(x1 - 0.16, x1 - 0.08, y0, y1 - 0.07, z0 + 0.05, z1 - 0.05, "railing")
        else:
            vis.add_box(x0, x1, y0, y1, z0, z1, "wood_frame", override_hex=hex_col, bevel=0.012)

        if fx.get("collides", True):
            col.add_box(x0, x1, y0, y1, z0, z1, "wood_frame")

    def compile_one_building(
        ir: dict[str, Any],
        out_dir: Path,
        save_blend: bool,
        *,
        bake_gi: bool = False,
        gi_samples: int = 16,
        gi_res: int | None = None,
    ) -> dict[str, Any]:
        # Reset Blender scene cleanly
        bpy.ops.wm.read_factory_settings(use_empty=True)
        scene = bpy.context.scene

        bld_id = str(ir["id"])
        materials_spec = ir.get("materials", {})
        bounds = ir["bounds"]
        bx0, bz0 = float(bounds["x"]), float(bounds["z"])
        bw, bd = float(bounds["w"]), float(bounds["d"])
        bx1, bz1 = bx0 + bw, bz0 + bd
        stories = int(ir["stories"])
        story_h = float(ir["story_height"])
        total_h = float(stories) * story_h
        wall_t = float(ir.get("wall_thickness", 0.22))
        part_t = float(ir.get("partition_thickness", 0.16))
        slab_t = float(ir.get("slab_thickness", 0.18))
        door_h = float(ir.get("door_height", 2.45))

        ent = ir["entrance"]
        ent_x = float(ent["x"])
        ent_w = float(ent["width"])

        # Collections
        col_shell = bpy.data.collections.new("Shell")
        col_fitout = bpy.data.collections.new("FitOut")
        scene.collection.children.link(col_shell)
        scene.collection.children.link(col_fitout)

        # ---- 1. BUILD EXTERIOR SHELL ----
        shell_vis = BMeshBuilder("ShellMesh", materials_spec)
        shell_glass = BMeshBuilder("ShellGlass", materials_spec)
        shell_col = BMeshBuilder("ShellCol-colonly", materials_spec)

        # Ground floor foundation plinth + walkable ground slab (top exactly at y=0.0)
        shell_vis.add_box(bx0 - 0.05, bx1 + 0.05, -0.26, -0.02, bz0 - 0.05, bz1 + 0.05, "plinth", bevel=0.02)
        shell_vis.add_box(bx0, bx1, -0.02, 0.0, bz0, bz1, "floor")
        shell_col.add_box(bx0, bx1, -0.26, 0.0, bz0, bz1, "plinth")

        # Group windows by (floor, facade)
        wins_by_ff: dict[tuple[int, str], list[dict[str, Any]]] = {}
        for w in ir.get("windows", []):
            wins_by_ff.setdefault((int(w["floor"]), str(w["facade"])), []).append(w)

        # Per-story exterior walls with real doorway & window openings + cornice bands
        for f in range(stories):
            y0 = float(f) * story_h
            y1 = y0 + story_h

            # Front facade (+Z, axis="x", line = bz1 - wall_t/2)
            front_ops: list[dict[str, float]] = []
            if f == 0:
                front_ops.append({
                    "at": ent_x,
                    "width": ent_w,
                    "bottom": 0.0,
                    "top": door_h,
                    "kind": "door",
                })
            # Cut walkable floor-to-lintel balcony doors on upper floors (NO blocking wall/glass in ShellCol-colonly!)
            balcony_doors_f: list[dict[str, Any]] = []
            if f < len(ir.get("floors", [])):
                for d in ir["floors"][f].get("doors", []):
                    if d.get("kind") == "balcony":
                        balcony_doors_f.append(d)
                        front_ops.append({
                            "at": float(d["at"]),
                            "width": float(d["width"]),
                            "bottom": y0,
                            "top": y0 + float(d.get("height", 2.25)),
                            "kind": "door",
                        })
            for w in wins_by_ff.get((f, "front"), []):
                front_ops.append({
                    "at": float(w["at"]),
                    "width": float(w["width"]),
                    "bottom": float(w["bottom"]),
                    "top": float(w["top"]),
                    "kind": "window",
                })
            _emit_exterior_wall_with_openings(
                shell_vis,
                shell_col,
                axis="x",
                line=bz1 - wall_t * 0.5,
                start=bx0,
                end=bx1,
                thick=wall_t,
                y0=y0,
                y1=y1,
                openings=front_ops,
            )

            # Architectural perimeter casing & flush sill track around balcony doors (movable leaf is spawned in Godot!)
            for bd_door in balcony_doors_f:
                dat = float(bd_door["at"])
                dw = float(bd_door["width"])
                dh = float(bd_door.get("height", 2.25))
                mech = str(bd_door.get("mechanic", "sliding"))
                frame_mat = "railing" if mech == "sliding" else "wood_frame"
                jw = 0.055 if mech == "sliding" else 0.065
                d0, d1 = dat - dw * 0.5, dat + dw * 0.5
                # Side jambs & header casing
                shell_vis.add_box(d0, d0 + jw, y0, y0 + dh, bz1 - wall_t - 0.015, bz1 + 0.025, frame_mat)
                shell_vis.add_box(d1 - jw, d1, y0, y0 + dh, bz1 - wall_t - 0.015, bz1 + 0.025, frame_mat)
                shell_vis.add_box(d0 - 0.03, d1 + 0.03, y0 + dh - 0.06, y0 + dh + 0.04, bz1 - wall_t - 0.02, bz1 + 0.04, frame_mat, bevel=0.01)
                # Flush low threshold track (visual only, zero collider snag!)
                shell_vis.add_box(d0, d1, y0, y0 + 0.018, bz1 - wall_t, bz1 + 0.02, frame_mat)

            # Back facade (-Z, axis="x", line = bz0 + wall_t/2)
            back_ops = [
                {
                    "at": float(w["at"]),
                    "width": float(w["width"]),
                    "bottom": float(w["bottom"]),
                    "top": float(w["top"]),
                    "kind": "window",
                }
                for w in wins_by_ff.get((f, "back"), [])
            ]
            _emit_exterior_wall_with_openings(
                shell_vis,
                shell_col,
                axis="x",
                line=bz0 + wall_t * 0.5,
                start=bx0,
                end=bx1,
                thick=wall_t,
                y0=y0,
                y1=y1,
                openings=back_ops,
            )

            # Left facade (-X, axis="z", line = bx0 + wall_t/2, between front & back walls)
            left_ops = [
                {
                    "at": float(w["at"]),
                    "width": float(w["width"]),
                    "bottom": float(w["bottom"]),
                    "top": float(w["top"]),
                    "kind": "window",
                }
                for w in wins_by_ff.get((f, "left"), [])
            ]
            _emit_exterior_wall_with_openings(
                shell_vis,
                shell_col,
                axis="z",
                line=bx0 + wall_t * 0.5,
                start=bz0 + wall_t,
                end=bz1 - wall_t,
                thick=wall_t,
                y0=y0,
                y1=y1,
                openings=left_ops,
            )

            # Right facade (+X, axis="z", line = bx1 - wall_t/2)
            right_ops = [
                {
                    "at": float(w["at"]),
                    "width": float(w["width"]),
                    "bottom": float(w["bottom"]),
                    "top": float(w["top"]),
                    "kind": "window",
                }
                for w in wins_by_ff.get((f, "right"), [])
            ]
            _emit_exterior_wall_with_openings(
                shell_vis,
                shell_col,
                axis="z",
                line=bx1 - wall_t * 0.5,
                start=bz0 + wall_t,
                end=bz1 - wall_t,
                thick=wall_t,
                y0=y0,
                y1=y1,
                openings=right_ops,
            )

            # Inter-story beveled cornice belt course (hollow exterior perimeter ring strictly <= y0 so balcony thresholds stay flush!)
            if f > 0:
                c_out = 0.09
                c_in = 0.02
                cy0, cy1 = y0 - 0.14, y0 - 0.002
                # Front (+Z) & Back (-Z) exterior cornice strips
                shell_vis.add_box(bx0 - c_out, bx1 + c_out, cy0, cy1, bz1 - c_in, bz1 + c_out, "trim", bevel=0.016)
                shell_vis.add_box(bx0 - c_out, bx1 + c_out, cy0, cy1, bz0 - c_out, bz0 + c_in, "trim", bevel=0.016)
                # Left (-X) & Right (+X) exterior cornice strips
                shell_vis.add_box(bx0 - c_out, bx0 + c_in, cy0, cy1, bz0 + c_in, bz1 - c_in, "trim", bevel=0.016)
                shell_vis.add_box(bx1 - c_in, bx1 + c_out, cy0, cy1, bz0 + c_in, bz1 - c_in, "trim", bevel=0.016)

            # Corner architectural pilasters (stay strictly outside interior wall face)
            pil_w = min(0.20, wall_t - 0.01)
            for px0, px1 in ((bx0 - 0.04, bx0 + pil_w), (bx1 - pil_w, bx1 + 0.04)):
                for pz0, pz1 in ((bz0 - 0.04, bz0 + pil_w), (bz1 - pil_w, bz1 + 0.04)):
                    shell_vis.add_box(px0, px1, y0, y1, pz0, pz1, "trim", bevel=0.012)

        # Main entrance architectural surround (door jambs, lintel beam, fascia sign board)
        jamb_w = 0.07
        shell_vis.add_box(ent_x - ent_w * 0.5, ent_x - ent_w * 0.5 + jamb_w, 0.0, door_h, bz1 - wall_t - 0.02, bz1 + 0.03, "wood_frame", bevel=0.01)
        shell_vis.add_box(ent_x + ent_w * 0.5 - jamb_w, ent_x + ent_w * 0.5, 0.0, door_h, bz1 - wall_t - 0.02, bz1 + 0.03, "wood_frame", bevel=0.01)
        shell_vis.add_box(ent_x - ent_w * 0.5 - 0.06, ent_x + ent_w * 0.5 + 0.06, door_h, door_h + 0.09, bz1 - wall_t - 0.02, bz1 + 0.05, "wood_frame", bevel=0.012)
        # Fascia signboard backing above entrance
        shell_vis.add_box(ent_x - ent_w * 0.5 - 0.12, ent_x + ent_w * 0.5 + 0.12, door_h + 0.11, min(story_h - 0.16, door_h + 0.42), bz1, bz1 + 0.09, "roof", bevel=0.012)

        # Exterior window assemblies (frames, sills, mullions, glass)
        for win in ir.get("windows", []):
            _emit_window_assembly(shell_vis, shell_glass, win, wall_t)

        # Upper-floor balconies (flush threshold deck + 3-sided safety balustrade visual & colliders)
        for bal in ir.get("balconies", []):
            by = float(bal["floor"]) * story_h
            br = bal["rect"]
            rx0, rz0, rw, rd = float(br["x"]), float(br["z"]), float(br["w"]), float(br["d"])
            rx1, rz1 = rx0 + rw, rz0 + rd
            rh = float(bal.get("railing_height", 1.02))
            # Extend deck slab inward across exterior wall thickness so threshold meets interior upper slab with ZERO gap!
            deck_z0 = rz0 - wall_t
            shell_vis.add_box(rx0, rx1, by - 0.14, by, deck_z0, rz1, "trim", bevel=0.015)
            shell_col.add_box(rx0, rx1, by - 0.14, by, deck_z0, rz1, "trim")
            # Top & bottom rail along front & both side edges
            shell_vis.add_box(rx0, rx1, by + rh - 0.05, by + rh, rz1 - 0.06, rz1, "railing", bevel=0.008)
            shell_vis.add_box(rx0, rx1, by + 0.06, by + 0.10, rz1 - 0.05, rz1 - 0.01, "railing")
            shell_vis.add_box(rx0, rx0 + 0.06, by + rh - 0.05, by + rh, rz0, rz1, "railing")
            shell_vis.add_box(rx0 + 0.01, rx0 + 0.05, by + 0.06, by + 0.10, rz0, rz1, "railing")
            shell_vis.add_box(rx1 - 0.06, rx1, by + rh - 0.05, by + rh, rz0, rz1, "railing")
            shell_vis.add_box(rx1 - 0.05, rx1 - 0.01, by + 0.06, by + 0.10, rz0, rz1, "railing")
            # Front corner posts & evenly spaced pickets
            pickets = max(3, int(round(rw / 0.28)))
            for pi in range(pickets + 1):
                px = rx0 + 0.03 + (rw - 0.06) * (float(pi) / float(pickets))
                pw = 0.045 if pi in (0, pickets) else 0.024
                shell_vis.add_box(px - pw * 0.5, px + pw * 0.5, by, by + rh, rz1 - 0.045, rz1 - 0.015, "railing")
            # Side pickets
            side_pickets = max(2, int(round(rd / 0.30)))
            for si in range(side_pickets):
                pz = rz0 + 0.04 + (rd - 0.08) * (float(si) / float(side_pickets))
                shell_vis.add_box(rx0 + 0.015, rx0 + 0.045, by, by + rh, pz - 0.012, pz + 0.012, "railing")
                shell_vis.add_box(rx1 - 0.045, rx1 - 0.015, by, by + rh, pz - 0.012, pz + 0.012, "railing")
            # Solid 3-sided balustrade safety colliders so player can walk onto balcony and cannot fall off any edge!
            shell_col.add_box(rx0, rx1, by, by + rh, rz1 - 0.08, rz1, "railing")
            shell_col.add_box(rx0, rx0 + 0.08, by, by + rh, rz0, rz1, "railing")
            shell_col.add_box(rx1 - 0.08, rx1, by, by + rh, rz0, rz1, "railing")

        # Cambodia x Thailand covered five-foot-way veranda / arcade porch
        veranda = ir.get("veranda")
        if veranda:
            vr = veranda["rect"]
            vx0, vz0, vw, vd = float(vr["x"]), float(vr["z"]), float(vr["w"]), float(vr["d"])
            vx1, vz1 = vx0 + vw, vz0 + vd
            canopy_y = float(veranda["canopy_y"])
            # Veranda apron slab (flush top at -0.02 so ground entry is smooth)
            shell_vis.add_box(vx0, vx1, -0.26, -0.02, vz0, vz1, "veranda", bevel=0.015)
            shell_col.add_box(vx0, vx1, -0.26, -0.02, vz0, vz1, "veranda")
            # Sloped tropical veranda awning canopy + front fascia beam (kept strictly below Floor 1 balcony soffit!)
            canopy_top = min(canopy_y + 0.30, story_h - 0.15) if stories > 1 else (canopy_y + 0.30)
            fascia_top = min(canopy_y + 0.04, canopy_top - 0.08)
            fascia_bot = fascia_top - 0.10
            shell_vis.add_box(vx0 - 0.20, vx1 + 0.20, fascia_bot, fascia_top, vz0, vz1 + 0.22, "wood_frame", bevel=0.012)
            shell_vis.add_frustum_hip(
                vx0 - 0.24, vx1 + 0.24, vz0, vz1 + 0.28,
                fascia_top, canopy_top,
                inset_x=0.18, inset_z=0.18, mat_key="roof",
            )
            # Door-cleared veranda columns with base plinth & capital molding
            col_top = fascia_bot
            for col_spec in veranda.get("columns", []):
                cx = float(col_spec["x"])
                cz = float(col_spec["z"])
                cs = float(col_spec["size"])
                hs = cs * 0.5
                # Base plinth
                shell_vis.add_box(cx - hs - 0.04, cx + hs + 0.04, -0.02, 0.22, cz - hs - 0.04, cz + hs + 0.04, "plinth", bevel=0.012)
                # Column shaft
                shell_vis.add_box(cx - hs, cx + hs, 0.22, col_top - 0.12, cz - hs, cz + hs, "trim", bevel=0.015)
                # Capital molding
                shell_vis.add_box(cx - hs - 0.05, cx + hs + 0.05, col_top - 0.12, col_top, cz - hs - 0.05, cz + hs + 0.05, "trim", bevel=0.012)
                # Column collider
                shell_col.add_box(cx - hs, cx + hs, -0.02, col_top, cz - hs, cz + hs, "trim")

        # Roof assembly (flat parapet / Cambodia x Thailand gable_sea / stepped hip_sea)
        roof_style = str(ir.get("roof_style", "flat"))
        # Structural roof deck slab
        shell_vis.add_box(bx0, bx1, total_h, total_h + 0.18, bz0, bz1, "slab")
        shell_col.add_box(bx0, bx1, total_h, total_h + 0.18, bz0, bz1, "slab")

        if roof_style == "gable_sea":
            eave = 0.62
            ridge_along_x = bw >= bd
            peak_h = min(2.4, max(1.35, min(bw, bd) * 0.22))
            # Lower eave cornice skirt
            shell_vis.add_box(bx0 - eave, bx1 + eave, total_h + 0.08, total_h + 0.20, bz0 - eave, bz1 + eave, "trim", bevel=0.015)
            # True pitched gable prism
            shell_vis.add_prism_gable(
                bx0 - eave, bx1 + eave, bz0 - eave, bz1 + eave,
                total_h + 0.20, total_h + 0.20 + peak_h,
                ridge_along_x=ridge_along_x,
                mat_roof="roof", mat_gable="exterior",
            )
            # Raised Southeast Asian ridge cap beam
            if ridge_along_x:
                mid_z = (bz0 + bz1) * 0.5
                shell_vis.add_box(bx0 - eave - 0.05, bx1 + eave + 0.05, total_h + 0.16 + peak_h, total_h + 0.30 + peak_h, mid_z - 0.10, mid_z + 0.10, "trim", bevel=0.02)
            else:
                mid_x = (bx0 + bx1) * 0.5
                shell_vis.add_box(mid_x - 0.10, mid_x + 0.10, total_h + 0.16 + peak_h, total_h + 0.30 + peak_h, bz0 - eave - 0.05, bz1 + eave + 0.05, "trim", bevel=0.02)
        elif roof_style == "hip_sea":
            # Classic two-tier Cambodia x Thailand stepped hipped roof
            eave = 0.68
            tier1_h = 0.95
            tier2_h = min(1.65, max(0.95, min(bw, bd) * 0.14))
            shell_vis.add_box(bx0 - eave, bx1 + eave, total_h + 0.08, total_h + 0.20, bz0 - eave, bz1 + eave, "trim", bevel=0.015)
            # Lower hip skirt
            ins1_x = min(bw * 0.18, 2.2)
            ins1_z = min(bd * 0.18, 2.2)
            shell_vis.add_frustum_hip(
                bx0 - eave, bx1 + eave, bz0 - eave, bz1 + eave,
                total_h + 0.20, total_h + 0.20 + tier1_h,
                inset_x=ins1_x, inset_z=ins1_z, mat_key="roof",
            )
            # Stepped fascia band between tiers
            u_x0, u_x1 = bx0 - eave + ins1_x - 0.18, bx1 + eave - ins1_x + 0.18
            u_z0, u_z1 = bz0 - eave + ins1_z - 0.18, bz1 + eave - ins1_z + 0.18
            shell_vis.add_box(u_x0, u_x1, total_h + 0.16 + tier1_h, total_h + 0.30 + tier1_h, u_z0, u_z1, "trim", bevel=0.015)
            # Upper hip crown
            uw, ud = u_x1 - u_x0, u_z1 - u_z0
            if uw >= ud:
                ins2_z = max(0.1, ud * 0.46)
                ins2_x = min(uw * 0.32, ins2_z)
            else:
                ins2_x = max(0.1, uw * 0.46)
                ins2_z = min(ud * 0.32, ins2_x)
            shell_vis.add_frustum_hip(
                u_x0, u_x1, u_z0, u_z1,
                total_h + 0.30 + tier1_h, total_h + 0.30 + tier1_h + tier2_h,
                inset_x=ins2_x, inset_z=ins2_z, mat_key="roof",
            )
            # Ridge cap
            rx0, rx1 = u_x0 + ins2_x - 0.08, u_x1 - ins2_x + 0.08
            rz0, rz1 = u_z0 + ins2_z - 0.08, u_z1 - ins2_z + 0.08
            shell_vis.add_box(rx0, rx1, total_h + 0.28 + tier1_h + tier2_h, total_h + 0.42 + tier1_h + tier2_h, rz0, rz1, "trim", bevel=0.02)
        else:
            # Flat commercial/apartment roof with parapet walls + beveled coping
            par_h = 0.65
            par_t = 0.24
            shell_vis.add_box(bx0 - 0.06, bx1 + 0.06, total_h + 0.12, total_h + 0.22, bz0 - 0.06, bz1 + 0.06, "trim", bevel=0.015)
            shell_vis.add_box(bx0, bx1, total_h + 0.18, total_h + 0.18 + par_h, bz0, bz0 + par_t, "exterior")
            shell_vis.add_box(bx0, bx1, total_h + 0.18, total_h + 0.18 + par_h, bz1 - par_t, bz1, "exterior")
            shell_vis.add_box(bx0, bx0 + par_t, total_h + 0.18, total_h + 0.18 + par_h, bz0 + par_t, bz1 - par_t, "exterior")
            shell_vis.add_box(bx1 - par_t, bx1, total_h + 0.18, total_h + 0.18 + par_h, bz0 + par_t, bz1 - par_t, "exterior")
            # Parapet coping cap
            cap_y0, cap_y1 = total_h + 0.18 + par_h, total_h + 0.26 + par_h
            shell_vis.add_box(bx0 - 0.04, bx1 + 0.04, cap_y0, cap_y1, bz0 - 0.04, bz0 + par_t + 0.04, "trim", bevel=0.012)
            shell_vis.add_box(bx0 - 0.04, bx1 + 0.04, cap_y0, cap_y1, bz1 - par_t - 0.04, bz1 + 0.04, "trim", bevel=0.012)
            shell_vis.add_box(bx0 - 0.04, bx0 + par_t + 0.04, cap_y0, cap_y1, bz0 + par_t, bz1 - par_t, "trim", bevel=0.012)
            shell_vis.add_box(bx1 - par_t - 0.04, bx1 + 0.04, cap_y0, cap_y1, bz0 + par_t, bz1 - par_t, "trim", bevel=0.012)

        shell_objs: list[Any] = []
        for bld_obj in (
            shell_vis.finalize(col_shell, attach_materials=True, generate_uvs=True),
            shell_glass.finalize(col_shell, attach_materials=True, generate_uvs=True),
            shell_col.finalize(col_shell, attach_materials=False, generate_uvs=False),
        ):
            if bld_obj is not None:
                shell_objs.append(bld_obj)

        # ---- 2. BUILD INTERIOR FIT-OUT ----
        fit_vis = BMeshBuilder("FitOutMesh", materials_spec)
        fit_col = BMeshBuilder("FitOutCol-colonly", materials_spec)
        prototype_assets = ir.get("prototype_assets", {})
        fit_detail = BMeshBuilder("FitOutPropDetails", materials_spec) if prototype_assets else None
        prototype_materials = {}

        def emit_prototype(asset_id, origin, yaw=0.0):
            for part in prototype_assets[asset_id]["parts"]:
                material = part["material"]
                key = tuple(sorted(material.items()))
                if key not in prototype_materials:
                    mat_name = f"{bld_id}_prototype_finish_{len(prototype_materials)}"
                    materials_spec[mat_name] = material
                    prototype_materials[key] = mat_name
                separate = material.get("alpha", 1.0) < 0.99 or material.get("emission_strength", 0.0) > 0.0
                builder = fit_detail if separate else fit_vis
                builder.add_recipe_part(part, origin, yaw, prototype_materials[key])

        fit_extra_cols: list[Any] = []

        for fl in ir.get("floors", []):
            f = int(fl["floor"])
            y0 = float(fl["elevation"])
            y1 = y0 + story_h

            # Upper floor slabs with exact stairwell cutouts
            if f > 0:
                for sr in fl.get("slab_rects", []):
                    fit_vis.add_rect_slab(sr, y0 - slab_t, y0, "slab")
                    fit_col.add_rect_slab(sr, y0 - slab_t, y0, "slab")

            # Per-room zone floor finishes (flush +0.008m atop slab, clipped strictly around stairs & openings!)
            stair_holes_f: list[tuple[float, float, float, float]] = []
            for st in ir.get("stairs", []):
                if int(st["to_floor"]) == f:
                    op = st["opening"]
                    stair_holes_f.append((float(op["x"]), float(op["z"]), float(op["w"]), float(op["d"])))
                if int(st["from_floor"]) == f:
                    sr_st = st["rect"]
                    stair_holes_f.append((float(sr_st["x"]), float(sr_st["z"]), float(sr_st["w"]), float(sr_st["d"])))

            for room in fl.get("rooms", []):
                f_mat = str(room.get("floor_material", "floor"))
                raw_rects = room.get("floor_rects") or [room["rect"]]
                tiles: list[tuple[float, float, float, float]] = [
                    (float(r["x"]), float(r["z"]), float(r["w"]), float(r["d"])) for r in raw_rects
                ]
                for sh_hole in stair_holes_f:
                    nxt_tiles: list[tuple[float, float, float, float]] = []
                    for t in tiles:
                        nxt_tiles.extend(_subtract_rect_2d(t, sh_hole))
                    tiles = nxt_tiles
                for tx, tz, tw, td in tiles:
                    # Subtle 2.5cm seam inset so room zones read crisply like hotel-studio
                    inset = 0.025
                    if tw > 2 * inset + 0.05 and td > 2 * inset + 0.05:
                        fit_vis.add_box(tx + inset, tx + tw - inset, y0 + 0.001, y0 + 0.008, tz + inset, tz + td - inset, f_mat)

            if ir["style"] == "hotel" and f > 0:
                for corridor in fl.get("corridors", []):
                    r = corridor["rect"]
                    x0, x1 = r["x"] + 0.32, r["x"] + r["w"] - 0.32
                    middle = r["z"] + r["d"] * 0.5
                    fit_vis.add_box(x0, x1, y0 + 0.008, y0 + 0.017, middle - 0.48, middle + 0.48,
                                    "furn_linen", override_hex="#48645b")
                    for z in (middle - 0.43, middle + 0.43):
                        fit_vis.add_box(x0 + 0.03, x1 - 0.03, y0 + 0.017, y0 + 0.019, z - 0.012, z + 0.012,
                                        "furn_linen", override_hex="#bf9e66")

            # Interior partition walls (already split around doors & stairs)
            for seg in _wall_segments_for_floor(ir, f):
                fit_vis.add_rect_slab(seg, y0, y1, "interior_wall")
                fit_col.add_rect_slab(seg, y0, y1, "interior_wall")
                sx, sz, sw, sd = seg
                if ir["style"] in ("hotel", "office") and f == 0 and sw >= 2.0 and sd <= part_t + 0.01:
                    for desk in (fx for fx in ir["fixtures"] if fx["kind"] == "reception_counter" and fx["floor"] == 0):
                        dx, _, dz = desk["center"]
                        if sx <= dx <= sx + sw and 0.1 < dz - sz < 5.0:
                            midpoint = max(sx + 0.88, min(dx, sx + sw - 0.88))
                            _emit_framed_print(fit_vis, midpoint, 1.70, sz + sd, 1.52, 0.66, "#647a6d")

            # Doorway headers & wooden door frames (interior & bathroom doors only; entry/balcony are exterior Shell openings)
            for door in fl.get("doors", []):
                if door.get("kind") in ("entry", "balcony"):
                    continue
                dr = door["rect"]
                dh = float(door.get("height", door_h))
                fit_vis.add_rect_slab(dr, y0 + dh, y1, "interior_wall")
                fit_col.add_rect_slab(dr, y0 + dh, y1, "interior_wall")
                # Trim door jambs & lintel
                rx0, rz0, rw, rd = float(dr["x"]), float(dr["z"]), float(dr["w"]), float(dr["d"])
                if door.get("axis", "x") == "x":
                    fit_vis.add_box(rx0, rx0 + 0.05, y0, y0 + dh, rz0 - 0.015, rz0 + rd + 0.015, "wood_frame")
                    fit_vis.add_box(rx0 + rw - 0.05, rx0 + rw, y0, y0 + dh, rz0 - 0.015, rz0 + rd + 0.015, "wood_frame")
                    fit_vis.add_box(rx0, rx0 + rw, y0 + dh - 0.05, y0 + dh, rz0 - 0.015, rz0 + rd + 0.015, "wood_frame")
                else:
                    fit_vis.add_box(rx0 - 0.015, rx0 + rw + 0.015, y0, y0 + dh, rz0, rz0 + 0.05, "wood_frame")
                    fit_vis.add_box(rx0 - 0.015, rx0 + rw + 0.015, y0, y0 + dh, rz0 + rd - 0.05, rz0 + rd, "wood_frame")
                    fit_vis.add_box(rx0 - 0.015, rx0 + rw + 0.015, y0 + dh - 0.05, y0 + dh, rz0, rz0 + rd, "wood_frame")

            # Legacy kits keep their existing fixture meshes.
            if "light_circuits" not in ir:
                for room in fl.get("rooms", []):
                    rr = room["rect"]
                    rcx = float(rr["x"]) + float(rr["w"]) * 0.5
                    rcz = float(rr["z"]) + float(rr["d"]) * 0.5
                    lw = min(1.25, float(rr["w"]) * 0.42)
                    fit_vis.add_box(rcx - lw * 0.5, rcx + lw * 0.5, y1 - 0.06, y1 - 0.01, rcz - 0.10, rcz + 0.10, "light_fixture")

        for fx in ir.get("fixtures", []):
            if "asset" in fx:
                x, y, z = fx["center"]
                w, h, d = fx["size"]
                emit_prototype(fx["asset"], (x, y - h / 2, z))
                if fx.get("collides", True):
                    fit_col.add_box(x - w / 2, x + w / 2, y - h / 2, y + h / 2,
                                    z - d / 2, z + d / 2, "wood_frame")
            else:
                interactive = "light_circuits" in ir
                upholstered = interactive and ir["style"] in ("hotel", "office", "shophouse")
                _emit_detailed_fixture(fit_vis, fit_col, fx, interactive, upholstered)
        for circuit in ir.get("light_circuits", []):
            x, y, z = circuit["control"]
            if circuit["kind"] == "ceiling":
                nx, _, nz = circuit["control_normal"]
                hw, hd = (0.012, 0.042) if nx else (0.042, 0.012)
                fit_vis.add_box(x - hw, x + hw, y - 0.059, y + 0.059, z - hd, z + hd, "furn_ceramic", bevel=0.004)
                for lx, ly, lz in circuit["emitters"]:
                    fit_vis.add_box(lx - 0.26, lx + 0.26, ly + 0.156, ly + 0.212, lz - 0.14, lz + 0.14, "railing", bevel=0.013)
            else:
                base = y - 0.20
                fit_vis.add_box(x - 0.079, x + 0.079, base, base + 0.026, z - 0.079, z + 0.079, "railing", bevel=0.007)
                fit_vis.add_box(x - 0.019, x + 0.019, base + 0.026, y, z - 0.019, z + 0.019, "railing", bevel=0.004)
                fit_vis.add_box(x - 0.095, x + 0.095, y + 0.060, y + 0.077, z - 0.095, z + 0.095, "furn_headboard", bevel=0.004)
        for prop in ir.get("surface_props", []):
            if "asset" in prop:
                emit_prototype(prop["asset"], tuple(prop["center"]), prop["yaw"])
                continue
            x, y, z = prop["center"]
            w, h, d = prop["size"]
            yaw = prop["yaw"]
            if prop["kind"] == "cup":
                wall = 0.009
                fit_vis.add_box(x - w / 2, x + w / 2, y, y + wall, z - d / 2, z + d / 2, prop["material"], bevel=0.004)
                for sx in (-1, 1):
                    side = x + sx * (w - wall) / 2
                    fit_vis.add_box(side - wall / 2, side + wall / 2, y + wall, y + h, z - d / 2, z + d / 2, prop["material"], bevel=0.004)
                for sz in (-1, 1):
                    side = z + sz * (d - wall) / 2
                    fit_vis.add_box(x - w / 2 + wall, x + w / 2 - wall, y + wall, y + h, side - wall / 2, side + wall / 2, prop["material"], bevel=0.004)
            else:
                fit_vis.add_box(x - w / 2, x + w / 2, y, y + h, z - d / 2, z + d / 2, prop["material"], bevel=0.004, yaw=yaw)
                fit_vis.add_box(x - w / 2 + 0.005, x + w / 2 - 0.005, y + h * 0.22, y + h * 0.78,
                                z - d / 2 - 0.001, z + d / 2 + 0.001, "furn_pillow", yaw=yaw)

        # Stairs: treads, landings, stringers, handrails, posts + flush sloped ramp collider!
        for s_idx, st in enumerate(ir.get("stairs", [])):
            from_y = float(st["from_floor"]) * story_h
            to_y = float(st["to_floor"]) * story_h
            sr = st["rect"]
            bl = st["bottom_landing"]
            tl = st["top_landing"]
            steps = int(st["step_count"])
            riser = float(st["riser"])
            tread = float(st["tread"])
            dir_z = float(st.get("direction", [0.0, -1.0])[1])

            # Bottom landing (flush top at from_y so capsule steps onto ramp smoothly) & top landing (flush at to_y)
            fit_vis.add_rect_slab(bl, from_y - 0.04, from_y + 0.005, "stair", bevel=0.005)
            fit_col.add_rect_slab(bl, from_y - 0.06, from_y, "stair")
            fit_vis.add_rect_slab(tl, to_y - slab_t, to_y, "stair", bevel=0.005)
            fit_col.add_rect_slab(tl, to_y - slab_t, to_y, "stair")

            flight_start_z = float(bl["z"]) if dir_z < 0.0 else float(bl["z"]) + float(bl["d"])
            sx0 = float(sr["x"])
            sw = float(sr["w"])
            sx1 = sx0 + sw

            # Individual crisp beveled stair steps (visual only; collision is smooth sloped ramp!)
            for i in range(steps):
                step_z = flight_start_z + dir_z * (float(i) + 0.5) * tread
                step_top = from_y + float(i + 1) * riser
                fit_vis.add_box(
                    sx0 + 0.06, sx1 - 0.06,
                    step_top - riser, step_top,
                    step_z - tread * 0.5 - 0.01, step_z + tread * 0.5 + 0.01,
                    "stair", bevel=0.008,
                )

            run_len = float(steps) * tread
            rise_len = to_y - from_y
            slope_len = math.hypot(run_len, rise_len)
            angle = math.atan2(rise_len, run_len)
            # In Blender, +Y is -Z (Godot). Rising along -Z (dir_z < 0) means positive rotation around +X!
            rot_x_b = angle if dir_z < 0.0 else -angle
            mid_z = flight_start_z + dir_z * (run_len * 0.5)
            mid_y = (from_y + to_y) * 0.5
            mid_x = sx0 + sw * 0.5

            # Sloped stringers, handrails, and baluster posts along flight
            for rail_x in (sx0 + 0.035, sx1 - 0.035):
                fit_vis.add_sloped_box((rail_x, mid_y - 0.09, mid_z), (0.055, 0.16, slope_len + 0.08), rot_x_b, "railing")
                fit_vis.add_sloped_box((rail_x, mid_y + 0.88, mid_z), (0.05, 0.05, slope_len + 0.08), rot_x_b, "railing")
                post_indices = sorted({0, steps // 3, (2 * steps) // 3, steps})
                for pi in post_indices:
                    pz = flight_start_z + dir_z * float(pi) * tread
                    py = from_y + float(pi) * riser
                    fit_vis.add_box(rail_x - 0.02, rail_x + 0.02, py, py + 0.88, pz - 0.02, pz + 0.02, "railing")

            # Upper-floor stairwell safety guardrails around the open drop cutout (leaving top_landing exit open!)
            op = st["opening"]
            op_x0, op_x1 = float(op["x"]), float(op["x"]) + float(op["w"])
            op_z0, op_z1 = float(op["z"]), float(op["z"]) + float(op["d"])
            tl_z1 = float(tl["z"]) + float(tl["d"])
            hole_z0 = max(op_z0, tl_z1) if dir_z < 0.0 else op_z0
            hole_z1 = op_z1 if dir_z < 0.0 else min(op_z1, float(tl["z"]))
            guard_h = 0.90
            if hole_z1 > hole_z0 + 0.25:
                # Front/far drop edge across stairwell opening (z = hole_z1 when climbing -Z)
                edge_z = hole_z1 if dir_z < 0.0 else hole_z0
                fit_vis.add_box(op_x0, op_x1, to_y + guard_h - 0.05, to_y + guard_h, edge_z - 0.025, edge_z + 0.025, "railing")
                fit_vis.add_box(op_x0, op_x1, to_y + guard_h * 0.5 - 0.02, to_y + guard_h * 0.5 + 0.02, edge_z - 0.02, edge_z + 0.02, "railing")
                for gx in (op_x0 + 0.02, (op_x0 + op_x1) * 0.5, op_x1 - 0.02):
                    fit_vis.add_box(gx - 0.02, gx + 0.02, to_y, to_y + guard_h, edge_z - 0.02, edge_z + 0.02, "railing")
                # Side drop edge(s) facing into the upper room (skip side flush against exterior wall)
                usable_x0, usable_x1 = bx0 + wall_t, bx1 - wall_t
                for side_x, is_open_side in ((op_x0, op_x0 > usable_x0 + 0.35), (op_x1, op_x1 < usable_x1 - 0.35)):
                    if not is_open_side:
                        continue
                    fit_vis.add_box(side_x - 0.025, side_x + 0.025, to_y + guard_h - 0.05, to_y + guard_h, hole_z0, hole_z1, "railing")
                    fit_vis.add_box(side_x - 0.02, side_x + 0.02, to_y + guard_h * 0.5 - 0.02, to_y + guard_h * 0.5 + 0.02, hole_z0, hole_z1, "railing")
                    n_posts = max(2, int(round((hole_z1 - hole_z0) / 1.35)))
                    for gi in range(n_posts + 1):
                        gz = hole_z0 + (hole_z1 - hole_z0) * (float(gi) / float(n_posts))
                        fit_vis.add_box(side_x - 0.02, side_x + 0.02, to_y, to_y + guard_h, gz - 0.02, gz + 0.02, "railing")

            # Dedicated flush sloped stair ramp collider (-convcolonly -> ConvexPolygonShape3D in Godot!)
            ramp_thick = 0.14
            half_t = ramp_thick * 0.5
            # Shift center by -half_t along the rotated surface normal so TOP face sits exactly flush with step noses!
            n_shift_b = Matrix.Rotation(rot_x_b, 4, "X") @ Vector((0.0, 0.0, -half_t))
            # Convert Blender normal shift back to Godot delta: dg = (db.x, db.z, -db.y)
            ramp_center_g = (
                mid_x + n_shift_b.x,
                mid_y + n_shift_b.z,
                mid_z - n_shift_b.y,
            )
            ramp_builder = BMeshBuilder(f"StairRamp_{s_idx}-convcolonly", materials_spec)
            ramp_builder.add_sloped_box(
                ramp_center_g,
                (sw - 0.06, ramp_thick, slope_len),
                rot_x_b,
                "stair",
            )
            ramp_obj = ramp_builder.finalize(col_fitout, attach_materials=False, generate_uvs=False)
            if ramp_obj is not None:
                fit_extra_cols.append(ramp_obj)

        fit_objs: list[Any] = list(fit_extra_cols)
        fit_vis_obj = fit_vis.finalize(col_fitout, attach_materials=True, generate_uvs=True)
        fit_col_obj = fit_col.finalize(col_fitout, attach_materials=False, generate_uvs=False)
        fit_detail_obj = fit_detail.finalize(col_fitout, attach_materials=True, generate_uvs=True) if fit_detail else None
        for bld_obj in (fit_vis_obj, fit_col_obj, fit_detail_obj):
            if bld_obj is not None:
                fit_objs.append(bld_obj)

        # ---- 2b. OPTIONAL CYCLES BAKED GI + CONTACT AO ON UV2 (LightmapUV) ----
        gi_meta: dict[str, Any] = {"enabled": False}
        if bake_gi:
            import numpy as np  # type: ignore

            shell_vis_obj = bpy.data.objects.get("ShellMesh")
            shell_glass_obj = bpy.data.objects.get("ShellGlass")
            bake_targets = [o for o in (shell_vis_obj, fit_vis_obj) if o is not None and o.type == "MESH"]

            # 1. Create non-overlapping UV2 ('LightmapUV') and isolate per-mesh material slots
            for obj in bake_targets:
                mesh = obj.data
                if len(mesh.uv_layers) == 0:
                    uv1 = mesh.uv_layers.new(name="UVMap")
                else:
                    uv1 = mesh.uv_layers[0]
                    uv1.name = "UVMap"
                uv1.active_render = True
                uv2 = mesh.uv_layers.get("LightmapUV") or mesh.uv_layers.new(name="LightmapUV")
                mesh.uv_layers.active = uv2

                bpy.ops.object.select_all(action="DESELECT")
                obj.select_set(True)
                bpy.context.view_layer.objects.active = obj
                bpy.ops.object.mode_set(mode="EDIT")
                bpy.ops.mesh.select_all(action="SELECT")
                bpy.ops.uv.smart_project(
                    angle_limit=math.radians(66.0),
                    island_margin=0.0018,
                    area_weight=0.0,
                    correct_aspect=True,
                    scale_to_bounds=True,
                )
                bpy.ops.object.mode_set(mode="OBJECT")

                # Duplicate materials per mesh so ShellMesh & FitOutMesh never clobber each other's UV2 maps
                for slot in obj.material_slots:
                    if slot.material is not None:
                        m_copy = slot.material.copy()
                        m_copy.name = f"{obj.name}_{slot.material.name}"
                        slot.material = m_copy

            # 2. Hide colliders & glass during Cycles bake so daylight streams cleanly through windows/doors
            hidden_for_bake: list[Any] = []
            for o in bpy.data.objects:
                if o.name.endswith("-colonly") or o.name.endswith("-convcolonly") or o == shell_glass_obj or o == fit_detail_obj:
                    o.hide_render = True
                    hidden_for_bake.append(o)

            # 3. Configure Cycles CPU + OpenImageDenoise + daylight sky + warm interior ceiling fill lights
            scene.render.engine = "CYCLES"
            scene.cycles.device = "CPU"
            scene.cycles.samples = max(16, int(gi_samples))
            scene.cycles.use_adaptive_sampling = False
            if hasattr(scene.cycles, "use_light_tree"):
                scene.cycles.use_light_tree = True
            scene.cycles.use_denoising = True
            scene.cycles.denoising_input_passes = "RGB_ALBEDO_NORMAL"
            scene.cycles.max_bounces = 3
            scene.cycles.diffuse_bounces = 2
            scene.cycles.glossy_bounces = 1
            scene.cycles.transmission_bounces = 1
            scene.cycles.transparent_max_bounces = 4
            scene.cycles.sample_clamp_direct = 4.0
            scene.cycles.sample_clamp_indirect = 2.5
            scene.render.bake.margin = 6
            scene.render.bake.margin_type = "EXTEND"
            scene.render.bake.use_clear = True

            # World warm daylight sky
            world = bpy.data.worlds.new("BakeWorld")
            scene.world = world
            world.use_nodes = True
            w_bg = world.node_tree.nodes.get("Background")
            if w_bg is not None:
                w_bg.inputs["Color"].default_value = (0.76, 0.84, 0.92, 1.0)
                w_bg.inputs["Strength"].default_value = 1.05

            temp_bake_objs: list[Any] = []
            # Exterior soft warm sun (the sole directional light + World Sky -> zero multi-room light-tree noise!)
            sun_data = bpy.data.lights.new("BakeSun", type="SUN")
            sun_data.energy = 2.4
            sun_data.color = (1.0, 0.94, 0.82)
            sun_data.angle = math.radians(5.0)
            sun_obj = bpy.data.objects.new("BakeSun", sun_data)
            sun_obj.rotation_euler = (math.radians(42.0), math.radians(14.0), math.radians(32.0))
            scene.collection.objects.link(sun_obj)
            temp_bake_objs.append(sun_obj)

            # Warm matte ground bounce plane under building so veranda & eaves catch realistic upward bounce
            g_bm = bmesh.new()
            bmesh.ops.create_grid(g_bm, x_segments=1, y_segments=1, size=max(bw, bd) * 1.4)
            for v in g_bm.verts:
                v.co.z = -0.28
            g_mesh = bpy.data.meshes.new("BakeGround")
            g_bm.to_mesh(g_mesh)
            g_bm.free()
            g_mat = bpy.data.materials.new("BakeGroundMat")
            g_mat.use_nodes = True
            g_bsdf = g_mat.node_tree.nodes.get("Principled BSDF")
            if g_bsdf is not None:
                g_bsdf.inputs["Base Color"].default_value = _hex_to_linear_rgba("#a89e8c", 1.0)
                g_bsdf.inputs["Roughness"].default_value = 0.95
            g_mesh.materials.append(g_mat)
            g_obj = bpy.data.objects.new("BakeGround", g_mesh)
            scene.collection.objects.link(g_obj)
            temp_bake_objs.append(g_obj)

            # Silence mesh light_fixture emission during GI bake (prevents mesh-light Monte Carlo fireflies/blotches!)
            boosted_emit_mats: list[tuple[Any, float]] = []
            for mat in bpy.data.materials:
                if "light_fixture" in mat.name and mat.use_nodes:
                    bsdf = mat.node_tree.nodes.get("Principled BSDF")
                    if bsdf is not None:
                        old_val = float(bsdf.inputs["Emission Strength"].default_value)
                        bsdf.inputs["Emission Strength"].default_value = 0.0
                        boosted_emit_mats.append((bsdf, old_val))

            # Dedicated short-range Contact AO bake material (0.90m ray distance works inside enclosed rooms!)
            contact_ao_mat = bpy.data.materials.new("_BakeContactAO")
            contact_ao_mat.use_nodes = True
            ao_nt = contact_ao_mat.node_tree
            ao_nt.nodes.clear()
            ao_out_node = ao_nt.nodes.new("ShaderNodeOutputMaterial")
            ao_emit_node = ao_nt.nodes.new("ShaderNodeEmission")
            ao_shader_node = ao_nt.nodes.new("ShaderNodeAmbientOcclusion")
            ao_shader_node.samples = 16
            ao_shader_node.inputs["Distance"].default_value = 0.90
            ao_target_node = ao_nt.nodes.new("ShaderNodeTexImage")
            ao_nt.nodes.active = ao_target_node
            ao_nt.links.new(ao_shader_node.outputs["AO"], ao_emit_node.inputs["Color"])
            ao_nt.links.new(ao_emit_node.outputs["Emission"], ao_out_node.inputs["Surface"])

            # Shared glTF Material Output node group for standard glTF occlusionTexture on UV2
            gltf_ng = bpy.data.node_groups.get("glTF Material Output")
            if gltf_ng is None:
                gltf_ng = bpy.data.node_groups.new("glTF Material Output", "ShaderNodeTree")
                gltf_ng.interface.new_socket(name="Occlusion", in_out="INPUT", socket_type="NodeSocketFloat")

            baked_maps: dict[str, Any] = {}
            for obj in bake_targets:
                poly_count = len(obj.data.polygons)
                if gi_res is not None:
                    res = int(gi_res)
                else:
                    res = 512 if poly_count < 3200 else 1024

                ao_raw = bpy.data.images.new(f"{bld_id}_{obj.name}_AO_RAW", width=res, height=res, alpha=False, float_buffer=True)
                gi_hdr = bpy.data.images.new(f"{bld_id}_{obj.name}_GI_HDR", width=res, height=res, alpha=False, float_buffer=True)

                bpy.ops.object.select_all(action="DESELECT")
                obj.select_set(True)
                bpy.context.view_layer.objects.active = obj

                # Pass 1: Local Contact Ambient Occlusion (0.90m radius via ShaderNodeAmbientOcclusion + EMIT)
                # 4 shading samples x 16 AO rays = 64 AO rays/texel, crisp & fast inside enclosed interiors!
                orig_mats = [slot.material for slot in obj.material_slots]
                ao_target_node.image = ao_raw
                ao_nt.nodes.active = ao_target_node
                for slot in obj.material_slots:
                    slot.material = contact_ao_mat
                scene.cycles.samples = 4
                bpy.ops.object.bake(
                    type="EMIT",
                    margin=6,
                    margin_type="EXTEND",
                    use_clear=True,
                    uv_layer="LightmapUV",
                )
                for slot, orig_m in zip(obj.material_slots, orig_mats):
                    slot.material = orig_m

                ao_px = np.empty(res * res * 4, dtype=np.float32)
                ao_raw.pixels.foreach_get(ao_px)
                ao_px = ao_px.reshape((-1, 4))
                ao_luma = np.clip(ao_px[:, 0], 0.0, 1.0)
                # Crisp contact shadows under furniture/stairs/corners without pitch-black blotches
                ao_shaped = np.clip(np.power(ao_luma, 0.85) * 1.04, 0.24, 1.0)
                ao_out_px = np.ones((res * res, 4), dtype=np.float32)
                ao_out_px[:, 0] = ao_shaped
                ao_out_px[:, 1] = ao_shaped
                ao_out_px[:, 2] = ao_shaped

                ao_img = bpy.data.images.new(f"{bld_id}_{obj.name}_AO", width=res, height=res, alpha=False, float_buffer=False)
                # IMPORTANT: Set colorspace BEFORE foreach_set (changing it afterwards resets unpacked images in Blender 5.1)
                ao_img.colorspace_settings.name = "Non-Color"
                ao_img.pixels.foreach_set(ao_out_px.ravel())
                ao_img.update()
                ao_img.pack()
                bpy.data.images.remove(ao_raw)

                # Pass 2: Exact noise-free surface Albedo (1 spp) for AO-modulated warm indoor bounce
                albedo_hdr = bpy.data.images.new(f"{bld_id}_{obj.name}_ALB_HDR", width=res, height=res, alpha=False, float_buffer=True)
                temp_nodes: list[tuple[Any, Any]] = []
                for slot in obj.material_slots:
                    mat = slot.material
                    if mat is None or not mat.use_nodes:
                        continue
                    nt = mat.node_tree
                    t_node = nt.nodes.new("ShaderNodeTexImage")
                    t_node.image = albedo_hdr
                    nt.nodes.active = t_node
                    temp_nodes.append((nt, t_node))

                scene.cycles.samples = 1
                scene.cycles.use_denoising = False
                bpy.ops.object.bake(
                    type="DIFFUSE",
                    pass_filter={"COLOR"},
                    margin=6,
                    margin_type="EXTEND",
                    use_clear=True,
                    uv_layer="LightmapUV",
                )
                alb_px = np.empty(res * res * 4, dtype=np.float32)
                albedo_hdr.pixels.foreach_get(alb_px)
                alb_rgb = np.clip(alb_px.reshape((-1, 4))[:, :3], 0.0, 1.0)
                bpy.data.images.remove(albedo_hdr)

                # Pass 3: Multi-bounce Sun + Sky Daylight GI (clean 2-light setup -> zero multi-room blotches!)
                for _, t_node in temp_nodes:
                    t_node.image = gi_hdr
                scene.cycles.samples = max(16, int(gi_samples))
                scene.cycles.use_denoising = True
                bpy.ops.object.bake(
                    type="DIFFUSE",
                    pass_filter={"DIRECT", "INDIRECT", "COLOR"},
                    margin=6,
                    margin_type="EXTEND",
                    use_clear=True,
                    uv_layer="LightmapUV",
                )
                # Combine physical Cycles Sun+Sky bounce with smooth AO-modulated warm interior ceiling bounce
                hdr_px = np.empty(res * res * 4, dtype=np.float32)
                gi_hdr.pixels.foreach_get(hdr_px)
                hdr_px = hdr_px.reshape((-1, 4))
                sunsky_lin = np.maximum(hdr_px[:, :3], 0.0)
                ao_bounce = np.power(ao_shaped, 1.15)[:, None]
                warm_fill = alb_rgb * np.array([0.34, 0.295, 0.235], dtype=np.float32) * ao_bounce
                lin = sunsky_lin * 0.85 + warm_fill
                mapped = np.clip(lin / (1.0 + lin * 0.85), 0.0, 0.94)
                gi_out_px = np.ones((res * res, 4), dtype=np.float32)
                gi_out_px[:, :3] = mapped

                gi_img = bpy.data.images.new(f"{bld_id}_{obj.name}_GI", width=res, height=res, alpha=False, float_buffer=False)
                gi_img.colorspace_settings.name = "sRGB"
                gi_img.pixels.foreach_set(gi_out_px.ravel())
                gi_img.update()
                gi_img.pack()
                bpy.data.images.remove(gi_hdr)

                # Remove temporary bake target nodes
                for nt, t_node in temp_nodes:
                    nt.nodes.remove(t_node)

                # Wire AO -> glTF Material Output (Occlusion) & GI -> Principled BSDF (Emission Color) on UV2
                emissive_strength = 0.40 if obj.name == "ShellMesh" else 0.48
                for slot in obj.material_slots:
                    mat = slot.material
                    if mat is None or not mat.use_nodes:
                        continue
                    nt = mat.node_tree
                    bsdf = nt.nodes.get("Principled BSDF")
                    if bsdf is None:
                        continue
                    uv_node = nt.nodes.new("ShaderNodeUVMap")
                    uv_node.uv_map = "LightmapUV"

                    ao_tex = nt.nodes.new("ShaderNodeTexImage")
                    ao_tex.image = ao_img
                    nt.links.new(uv_node.outputs["UV"], ao_tex.inputs["Vector"])

                    gltf_out = nt.nodes.new("ShaderNodeGroup")
                    gltf_out.node_tree = gltf_ng
                    gltf_out.name = "glTF Material Output"
                    nt.links.new(ao_tex.outputs["Color"], gltf_out.inputs["Occlusion"])

                    if "light_fixture" not in mat.name:
                        gi_tex = nt.nodes.new("ShaderNodeTexImage")
                        gi_tex.image = gi_img
                        nt.links.new(uv_node.outputs["UV"], gi_tex.inputs["Vector"])
                        nt.links.new(gi_tex.outputs["Color"], bsdf.inputs["Emission Color"])
                        bsdf.inputs["Emission Strength"].default_value = emissive_strength

                # Compute covered-texel means (exclude empty dark gutter background)
                ao_active = ao_luma[ao_luma > 0.001]
                gi_active = mapped[mapped.max(axis=1) > 0.005]
                baked_maps[obj.name] = {
                    "resolution": res,
                    "ao_mean": round(float(np.mean(ao_active)) if ao_active.size else float(np.mean(ao_shaped)), 4),
                    "gi_mean": round(float(np.mean(gi_active)) if gi_active.size else float(np.mean(mapped)), 4),
                    "emissive_strength": emissive_strength,
                }

            bpy.data.materials.remove(contact_ao_mat)

            # Restore boosted light_fixture emissions, visibility flags, and delete temporary bake helpers
            for bsdf, old_val in boosted_emit_mats:
                bsdf.inputs["Emission Strength"].default_value = old_val
            for o in hidden_for_bake:
                o.hide_render = False
            for o in temp_bake_objs:
                bpy.data.objects.remove(o, do_unlink=True)
            gi_meta = {"enabled": True, "samples": int(gi_samples), "maps": baked_maps}

        # ---- 3. EXPORT GLB & OPTIONAL .BLEND ----
        out_dir.mkdir(parents=True, exist_ok=True)
        shell_glb = out_dir / f"{bld_id}_shell.glb"
        fitout_glb = out_dir / f"{bld_id}_fitout.glb"
        blend_file = out_dir / f"{bld_id}.blend"

        def _export_selected(objs: list[Any], filepath: Path) -> dict[str, Any]:
            bpy.ops.object.select_all(action="DESELECT")
            tri_count = 0
            vert_count = 0
            for o in objs:
                o.select_set(True)
                if o.type == "MESH":
                    vert_count += len(o.data.vertices)
                    tri_count += sum(max(1, len(p.vertices) - 2) for p in o.data.polygons)
            if objs:
                bpy.context.view_layer.objects.active = objs[0]
            bpy.ops.export_scene.gltf(
                filepath=str(filepath),
                export_format="GLB",
                use_selection=True,
                export_yup=True,
                export_apply=True,
                export_texcoords=True,
                export_normals=True,
                export_materials="EXPORT",
                export_image_format="JPEG",
                export_jpeg_quality=88,
                export_animations=False,
                export_lights=False,
            )
            return {
                "path": str(filepath),
                "bytes": filepath.stat().st_size,
                "objects": [o.name for o in objs],
                "vertices": vert_count,
                "triangles": tri_count,
            }

        shell_info = _export_selected(shell_objs, shell_glb)
        fitout_info = _export_selected(fit_objs, fitout_glb)

        blend_path_str: str | None = None
        if save_blend:
            bpy.ops.object.select_all(action="DESELECT")
            bpy.ops.wm.save_as_mainfile(filepath=str(blend_file))
            blend_path_str = str(blend_file)

        return {
            "id": bld_id,
            "shell": shell_info,
            "fitout": fitout_info,
            "blend": blend_path_str,
            "gi": gi_meta,
        }

    # Parse CLI arguments after `--`
    argv = sys.argv[sys.argv.index("--") + 1 :] if "--" in sys.argv else []
    parser = argparse.ArgumentParser(description="Blender BMesh compiler for Building Forge")
    parser.add_argument("--manifest", help="Batch manifest JSON path")
    parser.add_argument("--ir", help="Single Building IR JSON path")
    parser.add_argument("--out-dir", help="Output directory for single IR mode")
    parser.add_argument("--save-blend", action="store_true", help="Save editable .blend file")
    parser.add_argument("--bake-gi", action="store_true", help="Bake Cycles CPU denoised GI + AO onto UV2")
    parser.add_argument("--gi-samples", type=int, default=16, help="Cycles samples per pixel for GI/AO bake")
    parser.add_argument("--gi-res", type=int, default=None, help="Override GI/AO lightmap resolution")
    args = parser.parse_args(argv)

    results: list[dict[str, Any]] = []
    report_path: str | None = None

    if args.manifest:
        manifest = json.loads(Path(args.manifest).read_text(encoding="utf-8"))
        report_path = manifest.get("report_path")
        for job in manifest["jobs"]:
            ir_path = Path(job["ir_path"])
            ir = json.loads(ir_path.read_text(encoding="utf-8"))
            out_dir = Path(job["out_dir"])
            save_blend = bool(job.get("save_blend", bool(ir.get("assets", {}).get("blend"))))
            bake_gi = bool(job.get("bake_gi", args.bake_gi))
            gi_samples = int(job.get("gi_samples", args.gi_samples))
            gi_res = job.get("gi_res", args.gi_res)
            results.append(compile_one_building(ir, out_dir, save_blend, bake_gi=bake_gi, gi_samples=gi_samples, gi_res=gi_res))
    elif args.ir:
        ir_path = Path(args.ir)
        ir = json.loads(ir_path.read_text(encoding="utf-8"))
        out_dir = Path(args.out_dir) if args.out_dir else ir_path.parent
        save_blend = bool(args.save_blend or ir.get("assets", {}).get("blend"))
        results.append(compile_one_building(ir, out_dir, save_blend, bake_gi=args.bake_gi, gi_samples=args.gi_samples, gi_res=args.gi_res))
    else:
        raise SystemExit("Provide either --manifest <file> or --ir <file>.")

    payload = {"ok": True, "compiled": results}
    if report_path:
        Path(report_path).write_text(json.dumps(payload, indent=2), encoding="utf-8")
    print(f"[building_forge] Compiled {len(results)} building(s) successfully.")


if __name__ == "__main__":
    # When invoked by Blender (`bpy` is importable), run compiler entrypoint
    try:
        import bpy  # noqa: F401
    except ImportError:
        raise SystemExit(
            "blender_compiler.py must be executed via Blender (--background --python blender_compiler.py -- ...), "
            "or via `python -m building_forge.cli bake`."
        )
    _run_blender_compile()
