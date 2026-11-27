# Borderline — World Map & Navigation

Gameplay feature · Godot open world

## One continuous world

Each district, exterior, and playable interior shares the same world coordinates. Entering a warehouse preserves the player, mission state, and active waypoint. Interior scene files are placed at their world entrances.

## Map and minimap

The original north-up full map opens during gameplay and supports pan, zoom, player position and heading, and placing or clearing a personal waypoint. Mission destinations, discovered points of interest, and the personal waypoint have distinct icons and text.

The minimap shares the same coordinates and markers. The first implementation displays a waypoint direction and distance. Route lines use the traversable road and footpath network once that data is in place.

## Discovery and campaign state

Districts, crossings, safehouses, services, and enterable interiors have stable map identifiers. Target persistent discovery and waypoint state in campaign saves. Mission progression can reveal selected points of interest.

## First playable

Walk from the Ban Klang market road into the freight warehouse and toward customs in one continuous district. Open the map indoors and outdoors. Place a waypoint, close the map, and verify that its distance changes during traversal.
