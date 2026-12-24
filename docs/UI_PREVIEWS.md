# Player layout previews

Every normal build runs `tools/render_ui_previews.py` and writes
`build/previews/VERSION/index.html`, SVG/PNG images and a hash manifest.
`build/previews/index.html` lists the version galleries, newest first. New
versions leave earlier directories intact; rebuilding the same version refreshes
only that version's working previews. Open the HTML locally to review portrait,
scrolled controls and landscape without installing the IPA. Build artifacts
remain outside Git. The first archived preview is0.2.12; earlier builds did not
generate these previews.

These are **approximate layout previews, not UIKit screenshots**. Both UIKit
controllers and the renderer call the same production `LMPlayerLayout.c`
functions for artwork, labels, progress, time and My Wave frames. The renderer
uses sample text and placeholder artwork. Fonts, native control decoration,
animation, accessibility and actual device scrolling still need an iPhone.
The preview footer states this limitation explicitly.

Regenerate without compiling the application:

```sh
python3 tools/render_ui_previews.py --output build/previews --png required
```

The project LLVM tools execute the shared C geometry. ImageMagick `convert`
produces PNGs; SVG previews remain available when it is absent. `--png required`
fails if PNG rendering is unavailable. The preview manifest records source,
controller, asset and artifact hashes and rejects changes during rendering.

The pipeline does not boot an emulator, request account data or capture private
screen content. Preview archives can accompany GitHub releases as a separate
download; they are not embedded into the IPA.
