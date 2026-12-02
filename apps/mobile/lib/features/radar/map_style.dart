// Стиль векторной карты Vibin для MapLibre.
//
// Данные — OpenStreetMap в схеме OpenMapTiles, тайлы и шрифты отдаёт OpenFreeMap
// (бесплатно, без ключа). Оформление — наше: песок/графит, мятная вода, пастельные
// объёмные здания, дороги как мягкие штрихи маркером, минимум подписей, без иконок POI.

import 'dart:convert';

class _Tone {
  final String bg, water, park, minor, major, highway, building, buildingTop, label, halo, rail;
  const _Tone({
    required this.bg,
    required this.water,
    required this.park,
    required this.minor,
    required this.major,
    required this.highway,
    required this.building,
    required this.buildingTop,
    required this.label,
    required this.halo,
    required this.rail,
  });
}

// Песочная тема.
const _sand = _Tone(
  bg: '#F3EDE2', // Sand
  water: '#BFE3D6', // mint, разбелённый
  park: '#DCE8CB', // sage, разбелённый
  minor: '#FFFFFF',
  major: '#F4C2A6', // peach
  highway: '#F3AFA4', // coral
  building: '#E6DAC6', // Dune
  buildingTop: '#B9B1F2', // lilac — высокие дома
  label: '#30313B', // Graphite
  halo: '#F3EDE2',
  rail: '#E0D5C2',
);

// Тёмная тема.
const _dark = _Tone(
  bg: '#16171D',
  water: '#1C3533',
  park: '#1D2820',
  minor: '#2A2B34',
  major: '#4F4EC0', // deep lavender
  highway: '#8584E8', // lavender
  building: '#23242D',
  buildingTop: '#3B3A78',
  label: '#A3A3AE',
  halo: '#16171D',
  rail: '#30313B',
);

/// JSON стиля целиком (MapLibre принимает строку, начинающуюся с «{»).
String vibinMapStyle({required bool dark}) {
  final t = dark ? _dark : _sand;
  const src = 'omt';
  const roadWidth = [
    'interpolate', ['exponential', 1.6], ['zoom'], //
    12, 0.6, 15, 3, 17, 10, 19, 26,
  ];
  Map<String, dynamic> roads(String id, List<String> classes, String color, double k) => {
        'id': id,
        'type': 'line',
        'source': src,
        'source-layer': 'transportation',
        'filter': ['in', ['get', 'class'], ['literal', classes]],
        'layout': {'line-cap': 'round', 'line-join': 'round'},
        'paint': {
          'line-color': color,
          'line-width': ['*', k, roadWidth],
        },
      };

  final style = {
    'version': 8,
    'name': 'Vibin ${dark ? 'dark' : 'sand'}',
    'glyphs': 'https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf',
    'sources': {
      src: {'type': 'vector', 'url': 'https://tiles.openfreemap.org/planet'},
    },
    'layers': [
      {
        'id': 'bg',
        'type': 'background',
        'paint': {'background-color': t.bg},
      },
      {
        'id': 'park',
        'type': 'fill',
        'source': src,
        'source-layer': 'park',
        'paint': {'fill-color': t.park},
      },
      {
        'id': 'green',
        'type': 'fill',
        'source': src,
        'source-layer': 'landcover',
        'filter': ['in', ['get', 'class'], ['literal', ['grass', 'wood', 'farmland']]],
        'paint': {'fill-color': t.park, 'fill-opacity': 0.8},
      },
      {
        'id': 'water',
        'type': 'fill',
        'source': src,
        'source-layer': 'water',
        'paint': {'fill-color': t.water},
      },
      {
        'id': 'waterway',
        'type': 'line',
        'source': src,
        'source-layer': 'waterway',
        'paint': {'line-color': t.water, 'line-width': 2},
      },
      {
        'id': 'rail',
        'type': 'line',
        'source': src,
        'source-layer': 'transportation',
        'filter': ['==', ['get', 'class'], 'rail'],
        'paint': {
          'line-color': t.rail,
          'line-width': 1.5,
          'line-dasharray': [3, 3],
        },
      },
      roads('road-path', ['path', 'track'], t.minor, 0.35),
      roads('road-minor', ['minor', 'service'], t.minor, 0.8),
      roads('road-major', ['primary', 'secondary', 'tertiary'], t.major, 1.0),
      roads('road-highway', ['motorway', 'trunk'], t.highway, 1.2),
      {
        // Объёмные здания: чем выше дом, тем ближе к лиловому.
        'id': 'buildings-3d',
        'type': 'fill-extrusion',
        'source': src,
        'source-layer': 'building',
        'minzoom': 14,
        'paint': {
          'fill-extrusion-color': [
            'interpolate', ['linear'], ['coalesce', ['get', 'render_height'], 8], //
            0, t.building, 12, t.building, 60, t.buildingTop,
          ],
          'fill-extrusion-height': [
            'interpolate', ['linear'], ['zoom'], //
            14, 0, 15.5, ['coalesce', ['get', 'render_height'], 8],
          ],
          'fill-extrusion-base': ['coalesce', ['get', 'render_min_height'], 0],
          'fill-extrusion-opacity': 0.92,
          'fill-extrusion-vertical-gradient': true,
        },
      },
      {
        'id': 'road-names',
        'type': 'symbol',
        'source': src,
        'source-layer': 'transportation_name',
        'minzoom': 15,
        'filter': ['in', ['get', 'class'], ['literal', ['primary', 'secondary', 'tertiary', 'minor']]],
        'layout': {
          'symbol-placement': 'line',
          'text-field': ['coalesce', ['get', 'name:ru'], ['get', 'name']],
          'text-font': ['Noto Sans Regular'],
          'text-size': 11,
          'text-letter-spacing': 0.04,
        },
        'paint': {'text-color': t.label, 'text-halo-color': t.halo, 'text-halo-width': 1.6},
      },
      {
        'id': 'places',
        'type': 'symbol',
        'source': src,
        'source-layer': 'place',
        'filter': ['in', ['get', 'class'], ['literal', ['suburb', 'neighbourhood', 'quarter']]],
        'layout': {
          'text-field': ['upcase', ['coalesce', ['get', 'name:ru'], ['get', 'name']]],
          'text-font': ['Noto Sans Bold'],
          'text-size': 12,
          'text-letter-spacing': 0.12,
        },
        'paint': {'text-color': t.label, 'text-halo-color': t.halo, 'text-halo-width': 2},
      },
    ],
  };
  return jsonEncode(style);
}
