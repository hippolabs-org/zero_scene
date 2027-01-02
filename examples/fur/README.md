# Fur

Dash and a puppy with fur from [scene_fur](../../packages/scene_fur) in an ordinary Flutter app.

![Dash and the puppy with fur](fur.jpg)

```sh
flutter run -d macos
```

Drag to look around and scroll to get closer. Turn off **Maps** to see what the fur looks like without any images.

`dart run tool/make_maps.dart` makes the images and models in `assets/` from the ones of the [standalone example](../macos_standalone/assets/SOURCES.md), which lists where they come from. It also gives the puppy a texture layout, which it does not have.

Start the app with the path of an existing folder in `FUR_CAPTURE` to write pictures there and quit.
