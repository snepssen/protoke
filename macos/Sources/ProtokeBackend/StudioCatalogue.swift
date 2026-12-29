// Written by scripts/studio_catalogue.py from the Python modules. Do not edit.

enum StudioCatalogue {
    static let json = #"""
{
 "defaults": {
  "accent": "#FFD400",
  "active": "#FFFFFF",
  "inactive": "#8A99A8",
  "sizeMode": "default",
  "smartSize": false,
  "spacing": "tight",
  "lineCount": 2,
  "lyricPosition": "lower",
  "lineGap": 1.2,
  "lyricDisplay": "lines",
  "focusX": 0.3,
  "focusWidth": 0.44,
  "focusY": 0.74,
  "focusAlign": "center",
  "focusSize": 0.12,
  "focusAhead": "words",
  "focusCount": 3,
  "focusFlow": "horizontal",
  "focusNextPlace": "right",
  "focusNextX": 0.0,
  "focusNextY": 0.0,
  "focusNextSize": 0.42,
  "focusSpacing": 0.3,
  "focusOpacity": 0.7,
  "focusLinger": 0.0,
  "visualMode": "ambient",
  "partyEffect": "shuffle",
  "lyricPalette": "custom",
  "motionControls": null,
  "extremeMode": false,
  "waveform": "off",
  "bpm": 0,
  "mwCmd": "mw transcribe --persist \"{input}\"",
  "engine": "auto",
  "face": false,
  "faceColor": "",
  "facePlacement": "upper",
  "faceScale": 0.62,
  "faceGlow": true,
  "faceMotion": 1.0,
  "faceBlink": 5.0,
  "faceDials": null,
  "faceStyle": "solid",
  "faceColumns": 36,
  "faceVisor": "flat",
  "visorPerformance": "classic",
  "visorSeed": 1729,
  "visorControls": null,
  "faceSound": false,
  "faceVocals": true,
  "separateVocals": true,
  "separationQuality": "fast",
  "keepVocalStem": false,
  "faceExpression": "visor",
  "preset": "medium",
  "renderer": "automatic",
  "automationPreset": "off",
  "automationIntensity": 1.0,
  "automationRoutes": null,
  "acousticQuality": "standard",
  "stemMode": "automatic",
  "lyricFree": false,
  "director": false,
  "directorIntensity": "moderate",
  "directorCreativity": "moderate",
  "directorAesthetic": "elegant",
  "directorSeed": 0,
  "directorReducedMotion": false,
  "directorGeneration": "e58",
  "directorLook": "auto",
  "directorDance": "automatic",
  "directorSubjects": "independent",
  "directorBankLeft": "master",
  "directorBankRight": "master",
  "directorBarHeight": 0.48,
  "directorBarBaseline": 0.661,
  "directorBarReach": 0.351,
  "directorMotion": false,
  "directorAbsurdity": 0.0,
  "directorEffects": {},
  "compositionMode": "auto",
  "artworkFraming": "auto",
  "compositionSide": "auto",
  "compositionFace": null,
  "directorProfile": "cinematic",
  "directorPitch": "subtle",
  "directorArtwork": "protect",
  "directorReducedFlashing": true,
  "directorLocks": [],
  "format": "landscape"
 },
 "options": {
  "formats": {
   "landscape": {
    "label": "Landscape",
    "detail": "Desktop · YouTube",
    "width": 1920,
    "height": 1080,
    "suffix": "",
    "inactive_y": 950,
    "sizes": {
     "big": [
      12,
      108,
      80
     ],
     "default": [
      24,
      72,
      54
     ],
     "dense": [
      36,
      54,
      42
     ]
    }
   },
   "portrait": {
    "label": "Portrait",
    "detail": "Shorts · Reels",
    "width": 1080,
    "height": 1920,
    "suffix": "-short",
    "inactive_y": 1450,
    "sizes": {
     "big": [
      10,
      96,
      72
     ],
     "default": [
      18,
      72,
      54
     ],
     "dense": [
      26,
      54,
      42
     ]
    }
   }
  },
  "motionDefaults": {
   "frame": false,
   "frameSpeed": 1.0,
   "frameStrength": 0.8,
   "lights": true,
   "lightsSpeed": 0.75,
   "lightsStrength": 0.55,
   "hue": false,
   "hueSpeed": 1.0,
   "hueStrength": 0.65,
   "enabled": [
    "bounce",
    "pulse",
    "bloom",
    "crest",
    "roll",
    "wave",
    "stretch",
    "vhs"
   ]
  },
  "motionOptions": {
   "shuffle": "Shuffle",
   "bounce": "Beat bounce",
   "pulse": "Centre pulse",
   "bloom": "Gradient bloom",
   "crest": "Outward crest",
   "roll": "Slow roll",
   "wave": "Travelling wave",
   "stretch": "Edge stretch",
   "vhs": "VHS slip"
  },
  "automationPresets": [
   "off",
   "minimal",
   "cinematic",
   "electronic",
   "industrial",
   "winter",
   "vocalist",
   "instrumental",
   "reduced-motion"
  ],
  "facePlacements": [
   "upper",
   "center",
   "lower"
  ],
  "facePlacementRatios": {
   "upper": 0.34,
   "center": 0.46,
   "lower": 0.62
  },
  "faceStyles": [
   "solid",
   "matrix"
  ],
  "directorProfiles": [
   "precision",
   "gentle",
   "cinematic",
   "electronic",
   "party"
  ],
  "visorProfiles": [
   "classic",
   "relaxed",
   "performer",
   "theatrical",
   "party"
  ],
  "faceDials": {
   "eye": {
    "openness": [
     0.0,
     1.0
    ],
    "bow": [
     -0.4,
     1.4
    ],
    "slant": [
     -1.2,
     1.2
    ],
    "hook": [
     0.0,
     1.4
    ],
    "roundness": [
     0.0,
     1.0
    ],
    "weight": [
     0.3,
     1.8
    ]
   },
   "mouth": {
    "width": [
     0.1,
     1.3
    ],
    "aperture": [
     0.0,
     1.2
    ],
    "curve": [
     -0.6,
     1.2
    ],
    "skew": [
     -1.0,
     1.0
    ],
    "jag": [
     0.0,
     1.2
    ],
    "weight": [
     0.3,
     1.8
    ]
   },
   "face": {
    "sharpness": [
     0.0,
     1.0
    ],
    "motion": [
     0.0,
     2.0
    ]
   }
  }
 },
 "systems": {
  "macos": {
   "font": "SF Pro Display",
   "fonts": [
    "SF Pro Display",
    "SF Pro Rounded",
    "Helvetica Neue",
    "Avenir Next",
    "Futura",
    "Geneva",
    "Lato",
    "Arial Black",
    "Impact",
    "Verdana",
    "Georgia"
   ],
   "ffmpegHint": "./start.sh (it offers to install ffmpeg), or: python3 bootstrap.py"
  },
  "windows": {
   "font": "Segoe UI",
   "fonts": [
    "Segoe UI",
    "Segoe UI Variable",
    "Bahnschrift",
    "Calibri",
    "Tahoma",
    "Trebuchet MS",
    "Arial Black",
    "Impact",
    "Verdana",
    "Georgia"
   ],
   "ffmpegHint": "start.bat (it offers to install ffmpeg), or: winget install Gyan.FFmpeg"
  },
  "linux": {
   "font": "DejaVu Sans",
   "fonts": [
    "DejaVu Sans",
    "Liberation Sans",
    "Noto Sans",
    "Ubuntu",
    "Cantarell",
    "FreeSans",
    "Arial Black",
    "Impact",
    "Verdana",
    "Georgia"
   ],
   "ffmpegHint": "./start.sh (it offers to install ffmpeg), or: python3 bootstrap.py"
  }
 },
 "expressions": [
  {
   "name": "visor",
   "label": "Visor smug",
   "face": "◤‿◥",
   "builtin": true,
   "dials": {
    "eye": {
     "openness": 1.0,
     "bow": 0.55,
     "slant": 0.34,
     "hook": 0.8,
     "roundness": 0.06,
     "weight": 1.0
    },
    "mouth": {
     "width": 0.84,
     "aperture": 0.0,
     "curve": 0.62,
     "skew": 0.34,
     "jag": 0.0,
     "weight": 1.0
    },
    "sharpness": 0.0,
    "motion": 1.0
   }
  },
  {
   "name": "grin",
   "label": "Visor grin",
   "face": "◤w◥",
   "builtin": true,
   "dials": {
    "eye": {
     "openness": 1.0,
     "bow": 0.62,
     "slant": 0.3,
     "hook": 0.85,
     "roundness": 0.05,
     "weight": 1.0
    },
    "mouth": {
     "width": 1.0,
     "aperture": 0.0,
     "curve": 0.66,
     "skew": 0.0,
     "jag": 0.9,
     "weight": 0.95
    },
    "sharpness": 0.0,
    "motion": 1.0
   }
  },
  {
   "name": "hooked",
   "label": "Hooked",
   "face": "︿﹀",
   "builtin": true,
   "dials": {
    "eye": {
     "openness": 1.0,
     "bow": 0.95,
     "slant": 0.05,
     "hook": 1.0,
     "roundness": 0.0,
     "weight": 0.78
    },
    "mouth": {
     "width": 1.0,
     "aperture": 0.0,
     "curve": 0.72,
     "skew": 0.0,
     "jag": 0.75,
     "weight": 0.86
    },
    "sharpness": 0.0,
    "motion": 1.0
   }
  },
  {
   "name": "sharp",
   "label": "Sharp",
   "face": "▶_◀",
   "builtin": true,
   "dials": {
    "eye": {
     "openness": 1.0,
     "bow": 0.1,
     "slant": -0.85,
     "hook": 0.55,
     "roundness": 0.0,
     "weight": 1.1
    },
    "mouth": {
     "width": 0.92,
     "aperture": 0.0,
     "curve": 0.22,
     "skew": 0.0,
     "jag": 0.85,
     "weight": 1.05
    },
    "sharpness": 1.0,
    "motion": 0.22
   }
  },
  {
   "name": "smug",
   "label": "Smug",
   "face": "¬‿¬",
   "builtin": true,
   "dials": {
    "eye": {
     "openness": 0.62,
     "bow": 0.18,
     "slant": 0.1,
     "hook": 0.3,
     "roundness": 0.1,
     "weight": 0.95
    },
    "mouth": {
     "width": 0.82,
     "aperture": 0.0,
     "curve": 0.58,
     "skew": 0.42,
     "jag": 0.0,
     "weight": 1.0
    },
    "sharpness": 0.0,
    "motion": 1.0
   }
  },
  {
   "name": "content",
   "label": "Content",
   "face": "^_^",
   "builtin": true,
   "dials": {
    "eye": {
     "openness": 1.0,
     "bow": 1.0,
     "slant": 0.0,
     "hook": 0.1,
     "roundness": 0.0,
     "weight": 0.95
    },
    "mouth": {
     "width": 0.88,
     "aperture": 0.0,
     "curve": 0.14,
     "skew": 0.0,
     "jag": 0.0,
     "weight": 1.0
    },
    "sharpness": 0.0,
    "motion": 1.0
   }
  },
  {
   "name": "happy",
   "label": "Happy",
   "face": "^w^",
   "builtin": true,
   "dials": {
    "eye": {
     "openness": 1.0,
     "bow": 1.0,
     "slant": 0.0,
     "hook": 0.1,
     "roundness": 0.0,
     "weight": 0.95
    },
    "mouth": {
     "width": 1.0,
     "aperture": 0.0,
     "curve": 0.62,
     "skew": 0.0,
     "jag": 0.95,
     "weight": 0.95
    },
    "sharpness": 0.0,
    "motion": 1.0
   }
  },
  {
   "name": "wide",
   "label": "Wide eyed",
   "face": "o_o",
   "builtin": true,
   "dials": {
    "eye": {
     "openness": 1.0,
     "bow": 0.4,
     "slant": 0.0,
     "hook": 0.0,
     "roundness": 1.0,
     "weight": 1.0
    },
    "mouth": {
     "width": 0.88,
     "aperture": 0.0,
     "curve": 0.1,
     "skew": 0.0,
     "jag": 0.0,
     "weight": 1.0
    },
    "sharpness": 0.0,
    "motion": 1.0
   }
  },
  {
   "name": "sleepy",
   "label": "Half asleep",
   "face": "-_-",
   "builtin": true,
   "dials": {
    "eye": {
     "openness": 0.24,
     "bow": 0.05,
     "slant": 0.0,
     "hook": 0.0,
     "roundness": 0.0,
     "weight": 1.0
    },
    "mouth": {
     "width": 0.86,
     "aperture": 0.0,
     "curve": 0.08,
     "skew": 0.0,
     "jag": 0.0,
     "weight": 1.0
    },
    "sharpness": 0.0,
    "motion": 1.0
   }
  },
  {
   "name": "delighted",
   "label": "Delighted",
   "face": "^o^",
   "builtin": true,
   "dials": {
    "eye": {
     "openness": 1.0,
     "bow": 1.0,
     "slant": 0.0,
     "hook": 0.1,
     "roundness": 0.0,
     "weight": 0.95
    },
    "mouth": {
     "width": 0.56,
     "aperture": 0.78,
     "curve": 0.1,
     "skew": 0.0,
     "jag": 0.0,
     "weight": 1.0
    },
    "sharpness": 0.0,
    "motion": 1.0
   }
  },
  {
   "name": "curious",
   "label": "Curious",
   "face": "owo",
   "builtin": true,
   "dials": {
    "eye": {
     "openness": 1.0,
     "bow": 0.4,
     "slant": 0.0,
     "hook": 0.0,
     "roundness": 1.0,
     "weight": 1.0
    },
    "mouth": {
     "width": 1.0,
     "aperture": 0.0,
     "curve": 0.62,
     "skew": 0.0,
     "jag": 0.9,
     "weight": 0.95
    },
    "sharpness": 0.0,
    "motion": 1.0
   }
  }
 ],
 "defaultExpression": "visor",
 "engines": [
  {
   "name": "mlx-parakeet",
   "label": "Parakeet (MLX)",
   "detail": "Apple silicon only · fastest on this Mac",
   "installHint": "pip install parakeet-mlx",
   "priority": 10,
   "model": "8ae155301e23d820d82aa60d24817c900e69e487"
  },
  {
   "name": "onnx-parakeet",
   "label": "Parakeet (ONNX)",
   "detail": "Free, runs on Windows, Linux and macOS",
   "installHint": "pip install 'onnx-asr[cpu,hub]'",
   "priority": 20,
   "model": "0bbb45a3365852604aef28b538a8f066f4ccaa85"
  },
  {
   "name": "macwhisper",
   "label": "MacWhisper (mw)",
   "detail": "macOS only · needs MacWhisper Pro",
   "installHint": "MacWhisper → Settings → Advanced → Command-Line Tool",
   "priority": 30,
   "model": null
  },
  {
   "name": "faster-whisper",
   "label": "Whisper (faster-whisper)",
   "detail": "Fallback · slower than Parakeet on CPU",
   "installHint": "pip install faster-whisper",
   "priority": 40,
   "model": "medium"
  }
 ],
 "separators": [
  {
   "name": "uvr",
   "label": "UVR models (audio-separator)",
   "detail": "Demucs and MDX-Net; downloads weights on first use",
   "installHint": "pip install 'audio-separator[cpu]' audioread",
   "priority": 10,
   "requires": [
    [
     "audio_separator",
     "audio-separator"
    ],
    [
     "audioread",
     "audioread"
    ],
    [
     "torch",
     "torch"
    ]
   ]
  },
  {
   "name": "demucs",
   "label": "Demucs",
   "detail": "Fast, some backing left in the vocal",
   "installHint": "pip install demucs",
   "priority": 20,
   "requires": [
    [
     "demucs",
     "demucs"
    ]
   ]
  }
 ],
 "separationModels": [
  "UVR-MDX-NET-Inst_HQ_3.onnx",
  "htdemucs.yaml"
 ],
 "musicModelMB": 588,
 "components": [
  "speech",
  "speechBackup",
  "acoustic",
  "separation"
 ],
 "events": {
  "SESSION.PREVIOUS_TERMINATION": [
   "desktop",
   "startup",
   "A previous session ended unexpectedly."
  ],
  "PREPARE.FAILED": [
   "backend",
   "prepare",
   "Track preparation failed."
  ],
  "PROJECT.INVALID": [
   "backend",
   "project",
   "A project or asset could not be opened."
  ],
  "MODEL.UNAVAILABLE": [
   "backend",
   "recognition",
   "A required speech or separation model is unavailable."
  ],
  "RENDER.STARTED": [
   "compositor",
   "compose",
   "Composition started."
  ],
  "RENDER.DEVICE_LOST": [
   "compositor",
   "compose",
   "The graphics device was lost."
  ],
  "RENDER.SHADER": [
   "compositor",
   "compose",
   "The graphics shader failed validation or compilation."
  ],
  "RENDER.MEMORY": [
   "compositor",
   "compose",
   "The graphics memory or allocation budget was exceeded."
  ],
  "RENDER.FAILED": [
   "compositor",
   "compose",
   "Composition failed."
  ],
  "RENDER.COMPATIBILITY": [
   "backend",
   "compose",
   "The compatibility renderer was selected."
  ],
  "ENCODE.FALLBACK": [
   "ffmpeg",
   "encode",
   "Software encoding was selected after hardware encoding failed."
  ],
  "ENCODE.FAILED": [
   "ffmpeg",
   "encode",
   "Video encoding failed."
  ],
  "ENCODE.CANCELLED": [
   "desktop",
   "encode",
   "Video export was cancelled."
  ],
  "ENCODE.COMPLETED": [
   "desktop",
   "encode",
   "Video export completed."
  ],
  "PREVIEW.OPENED": [
   "compositor",
   "preview",
   "Prepared composition preview."
  ],
  "PREVIEW.RENDER_FAILED": [
   "desktop",
   "preview",
   "Live preview stopped. Reopen it to try a fresh device."
  ],
  "FIXTURE.FAILED": [
   "desktop",
   "fixture",
   "A built-in qualification check failed."
  ]
 },
 "supportFields": {
  "expected": "Expected behaviour",
  "actual": "Actual behaviour",
  "steps": "Steps to reproduce",
  "reproducible": "Reproducible",
  "newProject": "Reproduces in a new project",
  "fixture": "Reproduces with the built-in fixture"
 }
}
"""#
}
