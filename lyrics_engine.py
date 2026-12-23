"""
lyrics_engine.py — word-timed transcript JSON -> karaoke ASS subtitles.

Display model (two line slots, lower third):
  * Active line: white text, black outline; the word currently being voiced
    is rendered in the accent colour.
  * Inactive line (the line following the active one): steel grey, shown below.
  * When a line finishes, the inactive line becomes active and the next line
    appears below it.

Accepted JSON shapes:
  1. [{"timestamp": "MM:SS.mmm-MM:SS.mmm", "text": "word"}, ...]   (MacWhisper)
     (hours variant "HH:MM:SS.mmm" also accepted)
  2. {"segments": [{"words": [{"word": w, "start": s, "end": e}]}]} (Whisper)
  3. [{"start": s, "end": e, "text": w}, ...]
"""

import json
import random
import re
import math
import unicodedata
from itertools import groupby

import video_formats

# ---------------------------------------------------------------- parsing

def _parse_clock(t):
    """'MM:SS.mmm' or 'HH:MM:SS.mmm' -> seconds (float)."""
    parts = t.strip().split(":")
    parts = [p.replace(",", ".") for p in parts]
    if len(parts) == 3:
        h, m, s = parts
        return int(h) * 3600 + int(m) * 60 + float(s)
    if len(parts) == 2:
        m, s = parts
        return int(m) * 60 + float(s)
    return float(parts[0])


def load_words(json_path):
    """Return list of {'text': str, 'start': float, 'end': float}."""
    with open(json_path, "r", encoding="utf-8") as f:
        data = json.load(f)

    words = []

    def add(text, start, end):
        text = str(text).strip()
        if not text:
            return
        start, end = float(start), float(end)
        if end < start:
            start, end = end, start
        words.append({"text": text, "start": start, "end": end})

    if isinstance(data, dict) and "segments" in data:
        for seg in data["segments"]:
            wlist = seg.get("words") or []
            if wlist:
                for w in wlist:
                    add(w.get("word", w.get("text", "")),
                        w.get("start", 0), w.get("end", 0))
            else:
                add(seg.get("text", ""), seg.get("start", 0), seg.get("end", 0))
    elif isinstance(data, list):
        for entry in data:
            if "timestamp" in entry:
                ts = str(entry["timestamp"])
                sep = "-->" if "-->" in ts else "-"
                a, b = ts.split(sep, 1)
                add(entry.get("text", entry.get("word", "")),
                    _parse_clock(a), _parse_clock(b))
            else:
                add(entry.get("text", entry.get("word", "")),
                    entry.get("start", 0), entry.get("end", 0))
    else:
        raise ValueError("Unrecognised transcript JSON structure")

    words.sort(key=lambda w: w["start"])
    return words


# ---------------------------------------------------------------- line grouping

def load_transcript(json_path):
    """Return ``(words, preset_lines)`` for any transcript this tool writes.

    A corrected transcript carries its own line structure — the reference
    lyrics decide where lines break — and that shape is not a plain word list,
    so anything reading a transcript has to come through here rather than
    calling :func:`load_words` directly.
    """
    with open(json_path, "r", encoding="utf-8") as handle:
        data = json.load(handle)
    if isinstance(data, dict) and "lines" in data:
        preset_lines = [line["words"] for line in data["lines"]
                        if line.get("words")]
        return [word for line in preset_lines for word in line], preset_lines
    return load_words(json_path), None


def group_lines(words, max_chars=34, max_words=8, gap_break=1.2, measure=len):
    """Group words into display lines.

    A new line starts when: the pause before a word exceeds gap_break,
    the line would exceed max_chars, or it already has max_words words.
    """
    lines, cur = [], []
    for w in words:
        if cur:
            gap = w["start"] - cur[-1]["end"]
            length = measure(" ".join(x["text"] for x in cur) + " " + w["text"])
            if gap > gap_break or length > max_chars or len(cur) >= max_words:
                lines.append(cur)
                cur = []
        cur.append(w)
    if cur:
        lines.append(cur)
    return [{
        "words": ln,
        "start": ln[0]["start"],
        "end": ln[-1]["end"],
        "text": " ".join(w["text"] for w in ln),
    } for ln in lines]


def wrap_line(words, max_chars, max_words, measure=len):
    """Split one lyric line into balanced display chunks that fit."""
    chunks, cur = [], []
    for w in words:
        if cur:
            length = measure(" ".join(x["text"] for x in cur) + " " + w["text"])
            if length > max_chars or len(cur) >= max_words:
                chunks.append(cur)
                cur = []
        cur.append(w)
    if cur:
        chunks.append(cur)

    # Avoid a one- or two-word orphan flashing on its own when a preceding
    # chunk has room to share.
    if len(chunks) > 1:
        tail = chunks[-1]
        previous = chunks[-2]
        while len(tail) < 3 and len(previous) > 3:
            candidate = previous[-1:] + tail
            if (len(candidate) > max_words
                    or measure(" ".join(w["text"] for w in candidate)) > max_chars):
                break
            tail.insert(0, previous.pop())
    return chunks


# ---------------------------------------------------------------- ASS output

def _ass_time(s):
    s = max(0.0, s)
    cs = int(round(s * 100))
    h, rem = divmod(cs, 360000)
    m, rem = divmod(rem, 6000)
    sec, cs = divmod(rem, 100)
    return f"{h}:{m:02}:{sec:02}.{cs:02}"


def hex_to_ass(hex_color):
    """'#RRGGBB' -> ASS '&HBBGGRR&' (no alpha)."""
    h = hex_color.lstrip("#")
    r, g, b = h[0:2], h[2:4], h[4:6]
    return f"&H{b.upper()}{g.upper()}{r.upper()}&"


def _esc(text):
    return text.replace("{", "(").replace("}", ")").replace("\\", "/")


ASS_HEADER = """[Script Info]
Title: Lyric video subtitles
ScriptType: v4.00+
PlayResX: {play_res_x}
PlayResY: {play_res_y}
WrapStyle: 2
ScaledBorderAndShadow: yes

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Active,{font},{active_size},{active},{active},&H000000&,&H80000000,-1,0,0,0,100,100,0,0,1,{outline_w},2,5,60,60,0,1
Style: Inactive,{font},{inactive_size},{inactive},{inactive},&H000000&,&H80000000,-1,0,0,0,100,100,0,0,1,{outline_w_inactive},2,5,60,60,0,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Text
"""

# line-spacing modes: gap between line centres as a multiple of active size
SPACING_MODES = {"tight": 0.95, "normal": 1.25, "wide": 1.6}


def smart_size_mode(words, gap_break=1.2):
    """Pick a size mode from the track's natural phrasing: group words by
    pauses only, then look at the median phrase length in characters."""
    phrases = group_lines(words, max_chars=9999, max_words=999,
                          gap_break=gap_break)
    lens = sorted(len(p["text"]) for p in phrases)
    if not lens:
        return "default"
    median = lens[len(lens) // 2]
    if median <= 14:
        return "big"
    if median >= 30:
        return "dense"
    return "default"


def build_ass(lines, colors, font="Arial Black",
              active_size=72, inactive_size=54, gap=90, hold=0.35,
              video_width=1920, video_height=1080, inactive_y=None,
              lines_per_page=5, page_lead=0.65, lyric_position="lower", region=None):
    """Build the ASS document string.

    colors: {'accent': '#RRGGBB', 'active': '#RRGGBB', 'inactive': '#RRGGBB'}
    gap: distance in px between the active and inactive line centres
    """
    if inactive_y is None:
        inactive_y = video_height - 130
    lines_per_page = max(1, min(int(lines_per_page), 5))
    if lyric_position not in ("lower", "center"):
        lyric_position = "lower"
    accent = hex_to_ass(colors.get("accent", "#FFD400"))
    active = hex_to_ass(colors.get("active", "#FFFFFF"))
    inactive = hex_to_ass(colors.get("inactive", "#8A99A8"))
    choices = colors.get("active_choices")
    active_choices = []
    if isinstance(choices, (list, tuple)):
        active_choices = list(dict.fromkeys(
            hex_to_ass(colour) for colour in choices[:12]
            if isinstance(colour, str) and re.fullmatch(r"#[0-9A-Fa-f]{6}", colour)
        ))
        active_choices = [colour for colour in active_choices
                          if colour not in (accent, inactive)]

    out = [ASS_HEADER.format(
        play_res_x=video_width, play_res_y=video_height,
        font=font, active_size=active_size, inactive_size=inactive_size,
        active=active, inactive=inactive,
        outline_w=max(3, round(active_size / 17)),
        outline_w_inactive=max(2, round(inactive_size / 17)))]

    center_x = video_width//2 if not region else round((region[0]+region[2]/2)*video_width)

    def ev(style, start, end, y, text):
        if end - start < 0.01:
            return
        out.append(
            f"Dialogue: 0,{_ass_time(start)},{_ass_time(end)},{style},,0,0,0,"
            f"{{\\an5\\pos({center_x},{y})}}{text}\n")

    # Keep several lines on screen as a stable reading page. Only the colour
    # emphasis moves as the song advances; text no longer jumps after every
    # very short phrase.
    pages = [lines[i:i + lines_per_page]
             for i in range(0, len(lines), lines_per_page)]
    previous_colour = None
    rng = random.Random(colors.get("seed"))
    for page_index, page in enumerate(pages):
        line_colours = []
        for _ in page:
            eligible = [colour for colour in active_choices if colour != previous_colour]
            previous_colour = rng.choice(eligible or active_choices) if active_choices else active
            line_colours.append(previous_colour)
        previous_end = (pages[page_index - 1][-1]["end"]
                        if page_index else 0.0)
        show_from = max(previous_end, page[0]["start"] - page_lead)
        if page_index + 1 < len(pages):
            next_page = pages[page_index + 1]
            show_until = max(page[-1]["end"],
                             next_page[0]["start"] - page_lead)
        else:
            show_until = page[-1]["end"] + hold

        def draw_page(start, end, active_line, highlight=None):
            if region:
                first_y = round((region[1]+region[3]/2)*video_height-gap*(len(page)-1)/2)
            elif lyric_position == "center":
                first_y = round(video_height / 2 - gap * (len(page) - 1) / 2)
            else:
                first_y = inactive_y - gap * (len(page) - 1)
            for line_index, line in enumerate(page):
                is_current = line_index == active_line
                base_color = line_colours[line_index] if is_current else inactive
                parts = []
                for word_index, word in enumerate(line["words"]):
                    text = _esc(word["text"])
                    if (highlight and highlight[0] == line_index and
                            (highlight[1] == word_index or highlight[1] == -1 and word.get("timing_reliable", True))):
                        cue = highlight[2] if len(highlight) == 3 else None
                        if cue:
                            parts.append(f"{_esc(cue['prefix'])}{{\\c{accent}}}{_esc(cue['active'])}"
                                         f"{{\\c{base_color}}}{_esc(cue['suffix'])}")
                        else:
                            parts.append(f"{{\\c{accent}}}{text}{{\\c{base_color}}}")
                    else:
                        parts.append(text)
                prefix = f"{{\\c{base_color}}}" if is_current and active_choices else ""
                ev("Active" if is_current else "Inactive", start, end,
                   first_y + line_index * gap, prefix + " ".join(parts))

        cursor = show_from
        current_line = 0
        for line_index, line in enumerate(page):
            spoken = [w for w in line["words"] if w.get("timing_reliable", True)]
            if spoken and all(w.get("presentation") == "phrase" for w in spoken):
                start, end = spoken[0]["start"], spoken[-1]["end"]
                if start > cursor:
                    draw_page(cursor, start, current_line)
                draw_page(max(start, cursor), end, line_index, (line_index, -1))
                current_line = line_index
                cursor = max(cursor, end)
                continue
            runs = groupby(enumerate(line["words"]),
                           key=lambda item: (
                               item[0] if item[1].get("timing_reliable", True)
                               else None))
            for word_index, run in runs:
                timed = [word for _, word in run]
                start, end = timed[0]["start"], timed[-1]["end"]
                highlight = None
                if word_index is not None:
                    end = max(end, start + 0.05)
                    highlight = (line_index, word_index)
                if start > cursor:
                    draw_page(cursor, start, current_line)
                cues = timed[0].get("karaokeUnits", []) if highlight else []
                if cues:
                    cursor = max(start, cursor)
                    for cue in cues:
                        lo, hi = max(cursor, cue["start"]), min(end, cue["end"])
                        if hi <= lo:
                            continue
                        if lo > cursor:
                            draw_page(cursor, lo, line_index)
                        draw_page(lo, hi, line_index, (*highlight, cue))
                        cursor = hi
                    if end > cursor:
                        draw_page(cursor, end, line_index)
                else:
                    draw_page(max(start, cursor), end, line_index, highlight)
                current_line = line_index
                cursor = max(cursor, end)
        if show_until > cursor:
            draw_page(cursor, show_until, current_line)

    return "".join(out)


def reading_width(text):
    """Approximate em width without splitting graphemes or shaping the text here."""
    width = 0.
    for char in text:
        category = unicodedata.category(char)
        if category[0] == "M" or category == "Cf":
            continue
        if unicodedata.east_asian_width(char) in ("W","F"):
            width += 1.03
        elif char.isspace() or char in "ijlI!.,'’|:":
            width += .34
        elif char in "MmWw@":
            width += .94
        elif char.isupper():
            width += .75
        else:
            width += .64
    return width


def display_layout(words, preset_lines, size_mode="default", spacing="tight",
                   smart=False, gap_break=1.2, video_format="landscape", region=None, karaoke=False):
    """Build the same reading lines and dimensions for the renderer and player."""
    if smart:
        if preset_lines:
            lens = sorted(len(" ".join(w["text"] for w in ln))
                          for ln in preset_lines)
            median = lens[len(lens) // 2] if lens else 24
            size_mode = ("big" if median <= 14 else
                         "dense" if median >= 30 else "default")
        else:
            size_mode = smart_size_mode(words, gap_break=gap_break)
    profile = video_formats.get_video_format(video_format)
    sizes = profile["sizes"]
    max_chars, active_size, inactive_size = sizes.get(
        size_mode, sizes["default"])
    measure = len
    if region and karaoke:
        measure = reading_width
        px = profile["width"]*region[2]*.94
        # Fit phrases by wrapping. An unusually long unsplittable token
        # still has to fit the safe width without changing its timing.
        longest = max((measure(w["text"]) for w in words),default=1.)
        active_size = round(min(active_size,px/max(1.,longest)))
        inactive_size = active_size
        max_chars = px/max(1,active_size)
    elif region:
        width,height = profile["width"],profile["height"]
        px = width*region[2]*.94
        max_chars = max(11,min(max_chars,round(px/(active_size*.63))))
        longest = max((sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in w["text"])
                       for w in words),default=1)
        active_size = round(min(active_size,height*region[3]/3.5,
                                max(min(width,height)*.031,px/(max_chars if longest<=max_chars else longest)*1.56)))
        inactive_size = active_size
    gap = round(active_size * SPACING_MODES.get(spacing,
                                                SPACING_MODES["tight"]))

    max_words = 3 if size_mode == "big" else 8
    if preset_lines:
        lines = []
        for ln in preset_lines:
            for chunk in wrap_line(ln, max_chars, max_words, measure=measure):
                lines.append({"words": chunk,
                              "start": chunk[0]["start"],
                              "end": chunk[-1]["end"],
                              "text": " ".join(w["text"] for w in chunk)})
    else:
        lines = group_lines(words, max_chars=max_chars, max_words=max_words,
                            gap_break=gap_break,measure=measure)
    return lines, size_mode, active_size, inactive_size, gap


def reading_baseline(profile, active_size, waveform):
    baseline = profile["inactive_y"]
    if waveform in ("center", "bottom"):
        width, height = profile["width"], profile["height"]
        bar_top = 0.935 * height - 0.105 * min(width, height)
        baseline = min(baseline, round(bar_top - active_size * 0.55 - height * 0.012))
    return baseline


def transcript_to_ass(json_path, ass_path, colors, font="Arial Black",
                      size_mode="default", spacing="tight", smart=False,
                      gap_break=1.2, line_count=5, lyric_position="lower",
                      video_format="landscape", waveform="off", timeline=None, region=None, karaoke=False):
    words, preset_lines = timeline if timeline is not None else load_transcript(json_path)
    profile = video_formats.get_video_format(video_format)
    lines, size_mode, active_size, inactive_size, gap = display_layout(
        words, preset_lines, size_mode=size_mode, spacing=spacing, smart=smart,
        gap_break=gap_break, video_format=video_format, region=region,karaoke=karaoke)
    if region and not karaoke:
        line_count = max(1,min(line_count,3,math.floor((region[3]*profile["height"]-active_size)/max(1,gap))+1))
    doc = build_ass(lines, colors, font=font, active_size=active_size,
                    inactive_size=inactive_size, gap=gap,
                    video_width=profile["width"],
                    video_height=profile["height"],
                    inactive_y=reading_baseline(profile, active_size, waveform),
                    lines_per_page=line_count,
                    lyric_position=lyric_position,region=region)
    with open(ass_path, "w", encoding="utf-8") as f:
        f.write(doc)
    return len(words), len(lines), size_mode


def _clip_face_motion(tags, begin, finish):
    """Retain the linear move and tilt at either end of a trimmed visor cue."""
    def between(a, b, t):
        return a + (b - a) * t

    def move(match):
        x, y, u, v = map(float, match.groups())
        values = [between(x, u, begin), between(y, v, begin),
                  between(x, u, finish), between(y, v, finish)]
        return r"\move(" + ",".join(f"{n:.3f}" for n in values) + ")"

    def tilt(match):
        a, b = map(float, match.groups())
        return rf"\frz{between(a, b, begin):.3f}\t(\frz{between(a, b, finish):.3f})"

    tags = re.sub(r"\\move\(([-.\d]+),([-.\d]+),([-.\d]+),([-.\d]+)\)", move, tags)
    return re.sub(r"\\frz([-.\d]+)\\t\(\\frz([-.\d]+)\)", tilt, tags)


def ass_excerpt(document, start, length):
    """Clip dialogue events while retaining the original page layout and colours."""
    out = []
    for line in document.splitlines():
        if line.startswith("Dialogue:"):
            fields = line.split(",", 3)
            low = max(0.0, _parse_clock(fields[1]) - start)
            high = min(length, _parse_clock(fields[2]) - start)
            if high - low < 0.01:
                continue
            if fields[3].startswith("Face,"):
                a, b = _parse_clock(fields[1]) - start, _parse_clock(fields[2]) - start
                if low > a or high < b:
                    fields[3] = _clip_face_motion(fields[3], (low - a) / (b - a), (high - a) / (b - a))
            fields[1:3] = [_ass_time(low), _ass_time(high)]
            line = ",".join(fields)
        out.append(line)
    return "\n".join(out) + "\n"
