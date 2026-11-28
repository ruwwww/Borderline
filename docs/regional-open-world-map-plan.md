# Regional open-world map plan

This document records the initial 64 × 48 km geography proposal. The [Regional Terrain Lab](terrain-generator.md) uses the later screenshot reference and starts at 144 × 112 km. Its current geography connects the shore to a low coastal plain, with mountain uplift farther inland.

## Scale decision

The current authored region is not yet a massive open world: `world/region/layout.gd` has bounds of 1,884 × 1,660 metres, and the README describes a playable region of about 1 × 0.9 km. Keep that scene as a dense urban district/prototype, not as the whole world.

Plan a fictional mainland/coastal province inspired by geographic patterns from Cambodia and eastern/southern Thailand. Initial world envelope: **64 × 48 km** (3,072 km²), with a **48 × 36 km** contiguous playable core and a **8 km** outer horizon/streaming context. These are design targets, not a committed engine terrain resolution. Use 2 × 2 km macro tiles (32 × 24) as world-planning and streaming units; subdivide those into smaller terrain/render/collision tiles only after profiling Godot. Preserve a single world coordinate system so roads, rivers, settlements, missions and map discovery share location data.

## Geographic composition

Use a west-to-east cross-section that lets the player read the whole region:

1. **Gulf coast and island chain (west/southwest edge):** broken bays, estuaries, mangroves and multiple islands of different sizes. Keep one inhabited port island, one resort/tourism cluster, working fishing villages, and uninhabited forest islands. Vary channels and distances; avoid evenly spaced decorative dots.
2. **Coastal mountain wall (behind the coast):** a long, irregular, forested range with steep watersheds and several lower passes. It divides wet coast from inland plains and gives the region a strong skyline. Add isolated limestone or granite massifs as secondary forms, not a uniform sawtooth ridge.
3. **Interior lowland basin:** broad alluvial floodplain with a large shallow lake/wetland complex, seasonal shorelines, reed beds, flooded forest, rice fields and elevated settlements. A main river skirts/feeds the basin and branches into distributaries and oxbows.
4. **Seasonal river connection:** one major trunk river and a visibly changing lake/river floodplain. A Tonle-Sap-like seasonal reversal is an ecological reference, not a requirement to literally copy the Mekong. Treat wet and dry extents as two hydrology states over the same map footprint, with floodable low terrain and dry-season channels.
5. **Northeast uplands and plateau edge:** gradually rise into rolling agricultural land, sandstone/rocky escarpments and forest patches. This contrasts with the central flat basin and gives space for border towns, quarries and long-distance roads.
6. **Southeast deltaic outlet:** lower, branching river land that reaches the gulf through an estuary, with a large urban/industrial port placed on naturally elevated banks.

This combines central low alluvial plains, the Tonle Sap/Mekong flood-pulse system, and the Cardamom-range barrier between inland areas and the Gulf coast. Cambodia's central plains surround the Tonle Sap area, while the Cardamom ranges lie between the lake/plain and Gulf coast; the MRC documents seasonal reverse flow and major lake expansion. These are useful landform and hydrology references, not a claim that the fictional map reproduces either country exactly. [JICA Cambodia environmental profile](https://www.jica.go.jp/overseas/cambodia/information/investment/__icsFiles/afieldfile/2025/01/31/12144754.pdf) · [Mekong River Commission: PMFM](https://www.mrcmekong.org/mrc-procedures/) · [Mekong River Commission: hydrology](https://www.mrcmekong.org/hydrology/)

## Land use and readable landmarks

- Place the largest city at the navigable river/estuary and regional road/rail junction, not in the middle of the wet basin.
- Put the existing Ban Klang freight/customs/civic district inside a secondary inland logistics town. It can be a dense, enterable urban subregion loaded from the same world coordinates.
- Space settlements along reliable high ground: port city, inland capital/market town, river crossing town, mountain pass town, agricultural villages and island settlements.
- Keep large quiet tracts between destinations: flooded forest, plantations, paddies, coastal forest, upland forest, wetlands and open water. The player's mental map should be shaped by coastline, basin, ridges and river bends before road density.
- Reserve landmark sites now as map-plan anchors: main port, lake edge, major river confluence, mountain pass, archipelago ferry hub, old town, industrial/freight district, border crossing, and a remote wetland settlement.

## Map-planning coordinates (not terrain vertices)

Use world X for west–east and Z for north–south; the map center is (0, 0). Approximate anchor envelopes in kilometres:

| Feature | Planning envelope / anchor |
|---|---|
| Coastal islands and bays | X −30 to −22; Z −20 to +20 |
| Coastal mountain range | X −24 to −12; mostly continuous N–S, with 3–5 passes |
| Central floodplain and lake | X −12 to +9; Z −14 to +13 |
| Northeast plateau/foothills | X +8 to +30; Z −20 to +18 |
| Main river | From NE uplands, meander SW along basin edge, then turn southeast through a major confluence/outlet |
| Primary port/city | Lower river/estuary near X +17, Z +13 (adjust to final coastline) |
| Secondary inland town / Ban Klang | X +2, Z −3, on a raised terrace near a bridge and freight corridor |

These are intentionally broad anchor areas. Coastline, drainage divides, catchments and flood elevations must be settled before road routing. Roads should then follow passes and stable terraces, bridge rivers at constrained crossing sites, and avoid pretending that a raised road ribbon over unmodified terrain is a finished road/terrain join.

## Scale and streaming implications

At 64 × 48 km, the current 1.88 × 1.66 km region becomes a local district-sized slice. World-map zoom levels should show (1) the full province, (2) districts/major routes, and (3) local street/building detail. Keep macro geography data separate from the current `world/region/layout.gd`; later terrain, road, settlement, biome and mission modules should consume stable map anchors rather than write directly into each other. Use hierarchical streaming: macro tiles for world ownership, finer terrain cells for LOD/collision, and local high-detail cells around the player. A 2 km tile is a planning unit only; actual tile size, terrain resolution and visibility/culling strategy need a benchmark scene before adoption.

## Next map-only work

1. Approve or revise the 64 × 48 km envelope and anchor envelopes.
2. Create a coarse map-layout asset with coast/islands, elevation regions, watersheds, river centerlines, lake wet/dry extents, and settlement anchors. Do not generate detailed terrain or roads in that pass.
3. Review it at provincial map scale and in a simple topographic preview. Reject the layout if the mountain/coast/lowland relationship, drainage, or travel distances do not read clearly.
4. Only after the macro layout is accepted, sample reference elevation/coast data and prototype terrain representation and streaming in Godot.

## Sources

- Mekong River Commission, [Procedures for the Maintenance of Flows on the Mainstream](https://www.mrcmekong.org/mrc-procedures/): seasonal flood pulse and reverse flow into Tonle Sap Lake.
- Mekong River Commission, [Hydrology](https://www.mrcmekong.org/hydrology/): basin and seasonal flow context.
- JICA, [Profile on Environmental and Social Considerations in Cambodia](https://www.jica.go.jp/overseas/cambodia/information/investment/__icsFiles/afieldfile/2025/01/31/12144754.pdf): central alluvial plains, Tonle Sap setting, and Cardamom ranges relative to the Gulf coast.
- UNESCO World Heritage Centre, [Dong Phayayen–Khao Yai Forest Complex](https://whc.unesco.org/en/list/590/): monsoon-forest habitat mosaics and regional biodiversity context for the northeastern uplands.
