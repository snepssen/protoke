# Making a karaoke video in E28

1. **Add media.** Drop audio, folders or a portable project onto the window. You can also use **+ ▾ → Add Audio…** (⌘O) or **Open Folder or Project…** (⇧⌘O). Protoke finds lyrics, artwork, stems and timed words beside each song automatically. In the Media queue you can attach or paste lyrics, replace the artwork or point to a vocal stem.
2. **Prepare.** Click **Prepare** in the toolbar or the Media inspector. One action runs everything the song still needs: it reuses timed words and stems, recognises lyrics if needed, separates vocals if enabled, and runs the optional acoustic pilot only when it is enabled and the input qualifies. Progress, the current stage and **Stop** appear only in the toolbar status. If an optional stage fails, the song keeps reliable word timing, and the status explains what was skipped.
3. **Review timing.** If any words need attention, Protoke opens **Sync** after preparation. The preview stays above the timeline. Use ⌥← and ⌥→ to step through words, **Audition Word** (⌥L) to listen to one, and **Save & Next** to accept a word. Highlighting granularity and phonetic review are in the Sync inspector.
4. **Shape the look.** Open **Studio** (⌘3). Every change appears in the live preview within about a quarter of a second, even during playback, and never repeats analysis:
   - **Look:** Artwork / Protogen / Hybrid, visible lines (two by default), typeface, size, position, highlighting, highlight colour.
   - **Direction:** Auto Director, profile, intensity, creativity, aesthetic, **Regenerate** (new seed), reduced motion and reduced flashing.
   - **Character:** visibility, face preset (For Posting stays exact), Matrix/Smooth, Flat/Curved, size, position, performance, **Face Editor…**
   - **Effects:** frame motion, edge lighting, equaliser.
5. **Preview.** Use Space to play or pause, scrub the bar, and choose 0.5×, 0.75× or 1×. ⌃⌘F gives a full-screen preview.
6. **Save.** **Save Portable Project…** (Export inspector, or the **+** menu) writes media, timing, direction and settings to one folder.
7. **Export.** Click **Export** in the toolbar, check the format, renderer and destination, then click **Export N Videos**. **Stop** in the toolbar cancels the export. **Resume N Unfinished** restarts it.
