# E26 Auto Director

Studio prepares the existing audio evidence, lyric draft and optional E24 pilot. In Look, **Direct the video automatically** opts a song into E26. Classic projects continue through their existing path. The Python service owns the plan. SwiftUI submits controls, presents preparation status and replaces the composition in the native preview at the current playhead. The same compilation path serves native export.

```mermaid
flowchart LR
  A[Master and aligned stems] --> S[Musical structure]
  T[Prepared lyrics and optional acoustic evidence] --> I[Director inputs]
  S --> I
  V[Artwork geometry, alpha and palette] --> I
  C[Creative controls and character settings] --> P[Seeded scene plan]
  I --> P
  P --> D[Direction snapshot]
  P --> R[Shared composition recipe]
  I --> R
  R --> M[Metal preview and export]
  R --> W[Flat wgpu path]
```

`stem_evidence` declares each signal’s role, identity and master offset. `music_structure` uses windowed onset autocorrelation, dynamic beat tracking, a four-beat-bar heuristic, pooled timbre and available stem features, novelty and repetition. It emits energy and rhythmic context, local tempo estimates and structural roles. Confidence describes the available evidence for visual decisions. Section labels and roles make no claims about genre, instrumentation identity or verse and chorus boundaries. Inferred structure can hold or miss transitions.

The run-time director only consumes fresh E24 observations after the existing qualified path accepts them. Otherwise it can use pre-existing native acoustic evidence or aligned stem features. The pitch lane filters isolated octave jumps, compares voiced F0 to a local register, and decays when evidence disappears. Unlabelled lead activity can drive a non-lexical accent on a procedural stage. Its interpretation remains unresolved. The director never publishes timing or changes recognition settings.

Apple Vision performs foreground, face and text geometry analysis on-device. It publishes the mask and geometry incrementally so an OCR timeout can still preserve the foreground. Original artwork receives the same aspect-contained transform for its stationary source and restoration mask. Typography, important edges and face/foreground regions are restored at source resolution up to the 4,096-pixel cap for derived rasters. Separate guarded background pixels can shift over the original plate when both foreground and a typography mask are available. The mask excludes strong local detail and leaves enough travel margin. The stage limits movement on the Christmas title image to light outside the protected regions because there is insufficient safe background for translation. Optional user masks are described in [portable projects](../../docs/project-portability.md).

Creative settings are orthogonal inputs. Intensity scales motion and accents. Creativity controls seeded transforms, variation, layout eligibility and supporting layers. Aesthetic supplies colour, shapes and motion character. They can intersect in the resulting appearance where rules govern shared limits. A profile sets useful defaults for the three controls. Regeneration changes seed, with separate locks for palette, layout and character intent. Palette locks apply within the current aesthetic. Layout locks apply within the current aspect. Protected artwork and readable regions constrain every profile.

The text engine groups and sizes lines for the available reading area. Colour or group highlighting follows the already resolved timeline. Pitch can move the group of lines subtly while the timeline continues to own the highlighted sound. Rapid phrases damp movement. Character intent only supplies a scene envelope for gaze, head motion, light and available stage position. E25 continues to own the mask, crooked rest, mouth samples, articulations and active controls. Classic settings remain supported.

Program and data remain local. The recipe uses image and subtitle assets with existing composition curves and routes. Flat wgpu reads these recipes. The curved visor layer requires Metal, and Compatibility supports classic exports. Auto Director uses the installed local runtime. Optional separation and recognition keep their existing controls and runtime requirements.
