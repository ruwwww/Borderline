# Regional settlement and network plan

The [regional road network research](regional-road-network-research.md) audits this first export and proposes the next approach at 320 × 256 km.

The preferred terrain is seed **88807732** at **320 × 256 km**. Regenerate it with rotation 17°, ocean target 25%, relief 100%, 2 erosion passes, lake cap 0.7%, and flood spread 0%. The planning layer takes the selected terrain's elevation and water rasters. It proposes places and regional travel corridors in the same local metre coordinates as the terrain.

The placement pass considers enough gently sloping land around a site, landmass size, access to fresh water and the coast, distance from other settlements, and flood exposure. It looks for a mainland port, inland hubs, towns, villages, and landing sites on suitable islands. Roles and names are functional placeholders for review.

The routing pass connects settlement tiers with terrain weighted paths. It prefers gentle grades, shares existing corridors where practical, and proposes alternate links where they add a different route. Ocean and lake cells block road routing. A road can cross a single river cell and records the crossing as a site for later investigation. Ferries use connected ocean cells and access points at the shore. At 1 km per sample, these are regional corridors for review. Detailed alignments, bridge dimensions, marine depths, and buildable footprints need finer data.

Open [Terrain Lab](../tools/terrain_lab/terrain_lab.tscn) with **F6** and use **Settlements & Network** to inspect the preview. The standard terrain export includes `settlement-network.json`, with stable identifiers, positions, paths, and crossing locations in local X/Z metres. The algorithm follows the terrain weighted costs approach described by Galin et al. [Procedural Generation of Roads](https://doi.org/10.1111/j.1467-8659.2009.01612.x)
