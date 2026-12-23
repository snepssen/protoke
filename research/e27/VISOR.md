# E27 invisible visor surface

The attached physical references show a projecting muzzle, sloped upper surface, broad side panels and LEDs attached to the visor. E27 interprets those properties in an original continuous surface. Its primary asset is the existing Matrix LED pattern and clocked E25 performance. The fursuit silhouette and visible material remain outside the scope of the projection.

The renderer casts a camera ray through the same quad used for the E25 visor and applies the inverse pose. The E27 local front surface follows

```text
z = depth - wrap*x*x - curl*y*y - slope*y
```

The front hit follows from a stable form of the quadratic root. The nearest outward-facing hit and rounded, tapered shoulder contour determine visibility. The frame uses the near intersection even with zero material opacity. The local normal controls foreshortening and emission. The visor remains anchored around a single virtual head centre. Turning the head does not translate the stage or move the eyes or mouth relative to the LED matrix.

Width, height, depth, taper, wrap, curl and slope are separate surface parameters. The rounded shoulder joins the visible front and side curvature without a mesh seam. Depth and the two curvatures have focused dials. E27 narrowed the default side curvature after the first real turn comparison made the far eye collapse too early. The wider, shallower projection supports moderate viewing angles. The diagnostic extreme view shows increasing occlusion and remains outside the default performance envelope.

The neutral view maps a hit back onto the original flat panel plane by calibrated perspective, preserving the original LED coordinates before pose rotation. The LED core and halo use the existing local cell rendering with analytic antialiasing. Grid bits remain interned in one resident buffer. The per-frame GPU payload is a small pose and material uniform. Curvature can change how a point is projected without invalidating the original mask or rest shape. The For Posting preset and transitions retain the E25 implementation.

The optional `geometry` object in `protoke.visor/1` selects the new surface. Existing composition fixtures without that object retain their E25 interpretation. E27 places no shell colour in the frame by default. **Show visor shell** enables material opacity and reflectivity separately. A visor-only Metal surface yields true alpha outside the LED cores and glow. The everyday MP4 stage is opaque. The flat ASS paths still serve FFmpeg and wgpu. Metal's software encoding fallback uses the same curved composition stream.
