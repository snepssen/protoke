"""Stable Matrix coverage and clocked controls for the native curved visor."""

from base64 import b64encode
from dataclasses import replace
from pathlib import Path
import math

import face_matrix
import face_performance
import lyric_sync
import face_render
from face_shapes import Mouth


SCHEMA = "protoke.visor/1"
SUFFIX = ".visor.json"


def eye_shapes(rest, pose):
    for i,openness in enumerate(pose.eyes):
        eye = rest.eye.with_openness(rest.eye.openness*openness)
        points = face_render.eye_outline(eye,mirrored=bool(i),sharpness=rest.sharpness)
        dx,dy = pose.gaze
        yield [(x+dx,y+dy) for x,y in points]


def compile_track(performance, settings, checkpoint=None):
    """Intern two-bit LED masks. Orientation and brightness have no effect on a mask."""
    return {**compile_motion(performance, settings, checkpoint), **header(performance.config, settings)}


#: Settings that only reach the track's header. A change to one of them
#: reuses the compiled motion (tests/test_face_identity.py).
HEADER_KEYS = ("faceColor", "accent", "faceGlow", "facePlacement", "faceScale", "_directorVisor")


def compile_motion(performance, settings, checkpoint=None):
    """The expensive part of a track: LED patterns and clocked frames."""
    rest = performance.resting
    c = performance.config
    columns = int(face_performance.number(settings.get("faceColumns"),face_matrix.DEFAULT_COLUMNS,20,160))
    bounds = face_render.matrix_bounds(rest)
    width = bounds[2]-bounds[0]
    rows = max(1,round((bounds[3]-bounds[1])*columns/width))
    stride = (rows*columns+3)//4
    identities = {}
    geometry = {}
    encoded = bytearray()

    def sample(shapes, group):
        key = (group,tuple(tuple(shape) for shape in shapes))
        if key not in geometry:
            cells,_ = face_matrix.lit_cells(shapes,columns=columns,bounds=bounds)
            mask = bytearray(stride)
            for column,row in cells:
                i = row*columns+column
                mask[i//4] |= group << (2*(i%4))
            if len(geometry) >= 768:
                geometry.clear()
            geometry[key] = bytes(mask)
        return geometry[key]

    frames = []
    for i,pose in enumerate(performance.poses):
        if checkpoint and i % face_performance.FPS == 0:
            checkpoint()
        # Quantize moving mesh parameters before scan conversion. The exact
        # preset is used for idle cells, including closed-eye preset shapes.
        mouth = pose.mouth if pose.mouth is rest.mouth else Mouth.of(round(v,3) for v in pose.mouth.values())
        eye_pose = replace(pose,eyes=tuple(round(v,3) for v in pose.eyes),gaze=tuple(round(v,1) for v in pose.gaze))
        mouth_geometry = face_render.mouth_outline(mouth,rest.sharpness)
        eyes = list(eye_shapes(rest,eye_pose))
        mask = bytes(a|b for a,b in zip(sample(mouth_geometry,1),sample(eyes,2)))
        if mask not in identities:
            identities[mask] = len(identities)
            encoded.extend(mask)
        frames.append([*(round(math.radians(v),6) for v in pose.angles),
                       *(round(v,5) for v in pose.position+pose.lighting),identities[mask]])
    return dict(schema=SCHEMA, sampleRate=performance.rate, fps=face_performance.FPS,
                columns=columns, rows=rows, stride=stride, patternCount=len(identities),
                patterns=b64encode(encoded).decode("ascii"), frames=frames,
                bounds=[2*v/face_render.UNIT for v in bounds])


def header(config, settings):
    """Colour, glow, placement and surface shape: cheap, recomputed on every edit."""
    c = config
    hex_value = settings.get("faceColor") or settings.get("accent") or "#4FE3F5"
    try:
        color = [int(hex_value[i:i+2],16)/255 for i in (1,3,5)]
    except (ValueError,TypeError):
        color = [.31,.89,.96]
    placement = settings.get("_directorVisor")
    raw = settings.get("visorControls")
    raw = raw if isinstance(raw,dict) else {}
    geometry = {
        "width": 1.21, "height": .69, "taper": .15, "slope": -.18,
        "depth": face_performance.number(raw.get("muzzleDepth"), .45, .22, .72),
        "wrap": .22+.34*c["curvature"], "curl": .36+.42*c["verticalCurvature"],
    }
    return dict(color=color, glow=settings.get("faceGlow",True),
                placement=placement[1] if placement else face_render.PLACEMENTS.get(settings.get("facePlacement"),.34),
                horizontalCenter=placement[0] if placement else .5,
                scale=face_performance.number(settings.get("faceScale"),.62,.15,1.2),
                shell=face_performance.number(raw.get("shell"),.58) if raw.get("showShell") is True else 0.,
                reflectivity=c["reflectivity"],curvature=c["curvature"],
                verticalCurvature=c["verticalCurvature"],geometry=geometry)


def write_track(path, motion, header):
    """Write a track from its motion (a dict, or the native tool's text) and header."""
    if isinstance(motion, dict):
        lyric_sync.write_json(path, {**motion, **header})
    else:
        lyric_sync.write_text(path, motion.with_header(header))


def path_for(ass):
    return str(Path(ass).with_suffix(SUFFIX))
