# scene_fur

Fur for any glTF model in Scene. It uses Scene's own materials and components, so it works in an ordinary Flutter app and needs neither the Metal host nor the patch in this repository.

```dart
final dog = await Node.fromGlbAsset('assets/dog.glb');
dog.addComponent(FurComponent(Fur()));
scene.add(dog);
```

The hair follows the skeleton, casts shadows and takes its color from the model. Its length adapts to the size of the model. The coat appears once it has grown in the background, which takes about a third of a second.

## Style a coat

```dart
Fur(
  length: .05,   // in the units of the mesh
  loft: .6,      // 0 lies flat, 1 stands up
  clump: .5,     // tufts
  furMap: FurMap.decode(furPng),
  combMap: FurMap.decode(combPng),
)
```

Both maps are ordinary images painted on the texture layout of the model (`TEXCOORD_0`).

| Map | Red | Green | Blue |
| --- | --- | --- | --- |
| `furMap` | Length, from bare to `length` | Density | Clumping, multiplied with `clump` |
| `combMap` | Left to right in the image | Down to up in the image | Not used |

Middle grey in the comb map makes the hair stand up. Without one, `comb` sets a single direction for the whole model.

Paint the density black where there is no hair, such as eyes, a nose or paws. Hair can also be limited to some mesh parts with `where` on the component.

## How it works

`Fur.strands` ribbons grow on each mesh part, 24,000 by default. The material cuts each into six fine hairs. Far away, fewer and wider ribbons are drawn. The ribbons are stored so that any leading part of them covers the skin evenly.

Models that share their meshes and a `Fur` object, such as copies made with `Node.clone`, share one coat. A coat takes about 22 MB on the GPU and the same again in memory.

Limits:

- The hair does not swing or react to wind.
- Files with hair curves (Alembic, USD or a Blender hair system) can't be imported.
- Morph targets move the skin but not the hair.
- It reads the joints of skinned meshes through an internal Scene member, because `extractMeshData` leaves them out.

The [example](../../examples/fur) shows two models with live controls.
