#!/usr/bin/env python3
"""Defer Montserrat loading without changing its font files or styles."""

import json
from pathlib import Path
import sys


def prepare_web_fonts(build: Path) -> None:
    manifest = build / 'assets/FontManifest.json'
    deferred = build / 'assets/DeferredFontManifest.json'
    families = json.loads(manifest.read_text(encoding='utf-8'))
    selected = [family for family in families if family['family'] == 'Montserrat']
    if not selected and deferred.is_file():
        selected = json.loads(deferred.read_text(encoding='utf-8'))
    if len(selected) != 1 or selected[0]['family'] != 'Montserrat':
        raise ValueError('Expected exactly one Montserrat font family')
    fonts = selected[0]['fonts']
    styles = {(font.get('weight', 400), font.get('style', 'normal'))
              for font in fonts}
    expected = {(weight, style) for weight in range(100, 1000, 100)
                for style in ('normal', 'italic')}
    if styles != expected or len(fonts) != len(expected):
        raise ValueError('Expected all regular and italic GoalX font weights')
    if any(not (build / 'assets' / font['asset']).is_file() for font in fonts):
        raise ValueError('A required GoalX font asset is missing')
    deferred.write_text(json.dumps(selected, separators=(',', ':')),
                        encoding='utf-8')
    manifest.write_text(json.dumps([family for family in families
                                   if family['family'] != 'Montserrat'],
                                  separators=(',', ':')),
                        encoding='utf-8')


if __name__ == '__main__':
    prepare_web_fonts(Path(sys.argv[1]))
