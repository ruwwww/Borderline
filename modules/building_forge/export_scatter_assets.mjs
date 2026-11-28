import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const source = process.argv[2];
if (!source) throw new Error("Pass the path to the scatter-props directory.");

const prototypes = {
  surface: "surface_csp_scatter_studio_blender_bmesh_portable_architecture.html",
  rack: "procedural_rack_csp_prop_scattering_studio.html",
  fridge: "fridge_cold_storage_csp_prop_scattering_studio.html",
};
const html = Object.fromEntries(Object.entries(prototypes)
  .map(([key, file]) => [key, fs.readFileSync(path.join(source, file), "utf8")]));
const readBetween = (text, start, end) => {
  const a = text.indexOf(start);
  const b = text.indexOf(end, a + start.length);
  if (a < 0 || b < 0) throw new Error("Missing prototype definition: " + start);
  return text.slice(a, b).trimEnd();
};
const section = (text, start) => readBetween(text, start, "\n/**");
const run = (code, globals = {}) => vm.runInNewContext(code, globals, { timeout: 1000 });

function geometryRecord(props, bottom, primitive) {
  return {
    shape: primitive.shape,
    pos: [props.x, props.y + bottom, props.z],
    dims: primitive.dims,
    material: primitive.material,
  };
}

class Group {
  constructor() { this.children = []; this.position = point(); this.rotation = {}; this.userData = {}; }
  add(mesh) { this.children.push(mesh); }
}
const point = () => ({ x: 0, y: 0, z: 0, set(x, y, z) { Object.assign(this, { x, y, z }); } });
class BoxGeometry {
  constructor(w, h, d) { this.shape = "cube"; this.dims = [w, h, d]; }
}
class CylinderGeometry {
  constructor(a, b, h) { this.shape = "cylinder"; this.dims = [2 * Math.max(a, b), h, 2 * Math.max(a, b)]; }
}
class Material { constructor(values) { Object.assign(this, values); } }
class Mesh { constructor(geometry, material) { Object.assign(this, { geometry, material, position: point() }); } }

function makeAsset(prop, elements, origin, mount = true) {
  const parts = elements.map(p => ({
    shape: p.shape,
    pos: p.pos,
    dims: p.dims,
    ...(p.rotX ? { rotX: p.rotX } : {}),
    material: p.material ?? {
      color: p.color,
      ...(p.emissive ? { emission_strength: 0.36 } : {}),
    },
  }));
  let bottom = 0;
  for (const p of parts) {
    const rotation = (p.rotX ?? 0) * Math.PI / 180;
    const vertical = (Math.abs(Math.cos(rotation)) * p.dims[1] + Math.abs(Math.sin(rotation)) * p.dims[2]) / 2;
    bottom = Math.min(bottom, p.pos[1] - vertical);
  }
  const size = [0, 0, 0];
  for (const p of parts) {
    if (mount) p.pos = [p.pos[0], p.pos[1] - bottom, p.pos[2]];
    const rotation = (p.rotX ?? 0) * Math.PI / 180;
    const cos = Math.abs(Math.cos(rotation)), sin = Math.abs(Math.sin(rotation));
    size[0] = Math.max(size[0], Math.abs(p.pos[0]) * 2 + p.dims[0]);
    size[1] = Math.max(size[1], p.pos[1] + (cos * p.dims[1] + sin * p.dims[2]) / 2);
    size[2] = Math.max(size[2], Math.abs(p.pos[2]) * 2 + sin * p.dims[1] + cos * p.dims[2]);
  }
  return { name: prop.name, prototype: prototypes[origin], size, parts, ...(prop.slots ? { slots: prop.slots } : {}) };
}

const surface = run(
  section(html.surface, "const PRESET_CATALOGS =") + "\n" +
  section(html.surface, "class PropRecipeBuilder") + "\n({ preset: PRESET_CATALOGS, builder: PropRecipeBuilder });");
const rack = run(
  section(html.rack, "const PROPS_CATALOG =") + "\n" +
  section(html.rack, "class RackGenerator") + "\n" +
  "const create = {" + readBetween(html.rack, "  createPropMesh(placement)", "\n  renderPlacements(") +
  "\n}; ({ catalog: PROPS_CATALOG, generator: RackGenerator, create });",
  { THREE: { Group, BoxGeometry, CylinderGeometry, Mesh, MeshStandardMaterial: Material,
    EdgesGeometry: class {}, LineSegments: Mesh, LineBasicMaterial: Material } });
const fridge = run(
  section(html.fridge, "const FRIDGE_CATALOGS =") + "\n" +
  section(html.fridge, "class FridgeGenerator") + "\n" +
  section(html.fridge, "class PropRecipeBuilder") + "\n" +
  "const materials = (" +
    readBetween(html.fridge, "    const isIndustrial = presetId ===", "    return map[key] || map.interior;")
      .replace("const isIndustrial", '() => { const presetId = "retail_cooler"; const isIndustrial') +
    " return map; })();\n({ preset: FRIDGE_CATALOGS, generator: FridgeGenerator, builder: PropRecipeBuilder, materials });",
  { THREE: { MeshStandardMaterial: Material, MeshPhysicalMaterial: Material } });

function finishMaterial({ color, roughness, metalness, opacity, emissiveIntensity }) {
  return {
    color,
    roughness,
    metallic: metalness,
    ...(opacity !== undefined ? { alpha: opacity } : {}),
    ...(emissiveIntensity !== undefined ? { emission_strength: emissiveIntensity } : {}),
  };
}

const assets = {};
const tabletop = ["coffee_mug", "potted_succulent", "notebook_stack", "mech_keyboard", "wireless_mouse",
  "pen_holder", "laptop_open", "floral_vase", "sanitizer_dispenser", "keycard_tray"];
for (const prop of [...surface.preset.personal_desk.props, ...surface.preset.front_desk.props]) {
  if (tabletop.includes(prop.id)) assets[prop.id] = makeAsset(prop, surface.builder.getParts(prop), "surface");
}
for (const prop of rack.catalog) {
  if (!["cardboard_md", "hardcover_book_set", "tall_binder", "plastic_tote"].includes(prop.id)) continue;
  const group = rack.create.createPropMesh.call({ debugGroup: new Group() }, { prop, x: 0, y: 0, z: 0, yawDeg: 0 });
  const parts = group.children.map(item => geometryRecord(item.position, prop.h / 2,
    { ...item.geometry, material: finishMaterial(item.material) }));
  assets[prop.id] = makeAsset(prop, parts, "rack");
}
const rackData = rack.generator.generate({
  width: 1.14, depth: 0.43, tiers: 3, baseClearHeight: 0.36, style: "wood", hasBackboard: true,
});
assets.lobby_bookcase = makeAsset({
  name: "Warm Oak Bookcase",
  slots: rackData.slots.map(s => ({ id: "tier_" + s.tierIndex, minX: s.minX, maxX: s.maxX,
    minZ: s.minZ, maxZ: s.maxZ, topY: s.minY, clearHeight: s.clearHeight })),
}, rackData.structuralParts.map(p => ({
  shape: "cube", pos: [p.x, p.y, p.z], dims: [p.w, p.h, p.d],
  color: p.type === "backboard" ? "#73563d" : "#9d7755",
})), "rack", false);

const retail = fridge.preset.retail_cooler;
for (const prop of retail.props) {
  if (["pet_soda_500", "pet_soda_1500", "sports_drink", "iced_coffee", "dairy_drink", "bento_box"].includes(prop.id)) {
    // PET and craft soda IDs lack "bottle", which is the prototype's bottle-family discriminator.
    const model = prop.id.startsWith("pet_soda") ? { ...prop, id: "pet_soda_bottle" } : prop;
    assets[prop.id] = makeAsset(prop, fridge.builder.getParts(model), "fridge");
  }
}
const fridgeData = fridge.generator.generate("retail_cooler", {
  ...retail.defaultDims, width: 1.02, depth: 0.66, height: 1.82, shelves: 4,
});
const closedDoors = fridgeData.doors.flatMap(door => door.primitives.map(part => ({
  ...part, pos: part.pos.map((v, i) => v + door.hingePos[i]),
})));
assets.retail_cooler = makeAsset({ name: retail.label, slots: fridgeData.surfaces }, [
  ...fridgeData.cabinetPrimitives, ...closedDoors,
].map(p => ({ ...p, material: finishMaterial(fridge.materials[p.materialKey]) })), "fridge", false);

const out = process.argv[3] ?? path.join(here, "scatter_assets.json");
fs.writeFileSync(out, JSON.stringify(assets, (_, value) =>
  typeof value === "number" ? Number(value.toFixed(6)) : value, 2) + "\n");
console.log("Exported " + Object.keys(assets).length + " prototype assets to " + out);
