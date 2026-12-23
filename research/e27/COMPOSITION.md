# E27 composition policy

The screenshot establishes three competing reading surfaces. E26's `visual_layout` assigned condensed artwork to a side slot, capped the character in a second slot, and sized type to a narrow third slot. The reading panel then made that division visible. The spotlight and surround were appropriate to the isolated spaces but made the video read like a slide. Earlier flat karaoke used a full-canvas background, a broad text block and a simple outline. E27 restores that hierarchy.

| Mode | Background | Character | Lyrics |
|---|---|---|---|
| Artwork | Aspect-preserved, full canvas on matching media | Hidden | Full-width lower overlay by default |
| Protogen | Black for the still layout and low-creativity directed look. Dark atmosphere under stronger looks | Prominent, with the existing visibility, size and placement controls | Lower overlay |
| Hybrid | The artwork uses the same framing as Artwork | Optional. Select left, right or use the lower estimated overlap with detected text and salient regions | Lower overlay |
| Automatic | Artwork or a procedural background according to the supplied media | The existing per-song Face choice selects Hybrid or Protogen when enabled | Same caption geometry as the selected mode |

Automatic uses Cover when the input aspect is within about 1.8% of the output. Otherwise it uses Fit with a black matte. Explicit Cover keeps the source aspect ratio and crops centrally. It can crop important features on mismatched artwork, so the Framing control offers Fit. Transparency and protected reference pixels use the image and restoration mask under the same transform. Uncertain motion classification holds the source plate steady. Lighting and safe depth patches use the existing bounded E26 channels.

New compositions use two lines. One line is available in Look and live preview. Existing line counts remain part of saved settings. The native renderer still uses libass to shape text and anchor the existing highlighting spans. E27 estimates display width for wrapping, including accented marks and wider characters. Font sizes stay stable across normal words and phrases. An exceptional unsplittable token can reduce the size to fit the safe width. User-selected fonts, size, spacing and text placement remain available. The stage uses outlines and controlled shadows over the background.

An enabled Auto Director still supplies deterministically generated scenes on the master grid. The three axes control intensity, decorations and aesthetic treatment within the current stage. In static composition the policy can produce a recipe without running musical feature analysis. Prepared-track changes to appearance and seed reuse the available evidence. Their cached voice observation key records the source evidence, so a change from fallback measurement to prepared aligned evidence produces the same result after project reopening.

Portable and referenced projects store the selected framing, composition, character visibility and line count as optional settings. Existing manifests without the composition setting reopen in the saved layout. An explicit new mode applies the correction. The frozen E26 snapshot and all manual timing, acoustic qualification, word and sound-group projections are independent of this visual policy.

## Known tradeoffs

Hybrid uses bounding geometry and the selected side. Dense illustrations can still compete with the character. Such inputs may benefit from Artwork mode or manual placement. Automatic framing chooses a conservative Fit instead of trying to infer a crop for every image. Artwork protection applies to the director's image effects. Caption and explicitly placed character overlays intentionally remain visible above the artwork.
