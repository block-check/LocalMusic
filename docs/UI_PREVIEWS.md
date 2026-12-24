# Player layout previews

Every normal build runs `tools/render_ui_previews.py` and writes
`build/previews/VERSION/*.png`. The root contains only version directories,
and the version directories contain only PNG images. Hash manifests are stored
separately in `build/preview-manifests/VERSION.json`. New
versions leave earlier directories intact; rebuilding the same version refreshes
only that version's working previews. Open the PNGs locally to review portrait,
scrolled controls and landscape without installing the IPA. Version0.2.14 adds
portrait and landscape loading scenes, for six PNGs in total. The spinner and
selected metadata illustrate preparation before audio is ready. Build artifacts
remain outside Git. The first archived preview is0.2.12; earlier builds did not
generate these previews.

These are **approximate layout previews, not UIKit screenshots**. Both UIKit
controllers and the renderer call the same production `LMPlayerLayout.c`
functions for artwork, labels, progress, time and the portrait My Wave frame. The renderer
uses sample text and placeholder artwork. Fonts, native control decoration,
animation, accessibility and actual device scrolling still need an iPhone.
The preview footer states this limitation explicitly.

Regenerate without compiling the application:

```sh
python3 tools/render_ui_previews.py --output build/previews --png required
```

The project LLVM tools execute the shared C geometry. ImageMagick `convert`
produces PNGs; generation fails if it is unavailable. The preview manifest records source,
controller, asset and artifact hashes and rejects changes during rendering.

The pipeline does not boot an emulator, request account data or capture private
screen content. Preview archives can accompany GitHub releases as a separate
download; they are not embedded into the IPA.
