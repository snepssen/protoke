# The website

`docs/index.html` is generated. Edit `docs/page.py`, the parts in `docs/sections` and
`docs/style.css`, then run `python3 docs/build.py`. `docs/build.py` and the `ecosystem`
files are copies from [site-core](https://github.com/snepssen/site-core) and are not
edited here. A push to `main` that changes `docs` publishes the page.

## The pictures

Everything shown is made by Protoke 2.0.0 on a Mac, with the song “Calm Before the Boom”
by Sir Snepssen. The song and its artwork are not covered by the MIT licence.

- **Windows** (`img/mac-*.webp`): the app's own window at 1280 × 800 points on a Retina
  display, captured without its shadow and saved as WebP. The corners are transparent.
  Use a song in a folder with a neutral name, because Export shows its path.
- **Clips** (`demo*.mp4`): `demo.mp4` is cut from a normal export, scaled to 720p and faded
  out. It is the only clip with sound. The two loops are 10 seconds at 540p, drawn by the
  same engine from the same project with other looks: Relay with the LED face, and Party
  Hard over the artwork.
- **Faces** (`img/face-*.webp`): each built-in expression, drawn by the renderer.

One file may be at most 5 MB and all clips together 8 MB. The release check enforces it.

## How it behaves

Clips play silently and only while they are visible. With reduced motion turned on they
wait for a click. Without scripting, the four workspaces stand one under another.
