#!/usr/bin/env python3
"""Validate the tvOS icon catalog and its referenced PNG layers."""
import json
from pathlib import Path
import struct
import unittest
import zlib


CATALOG = Path(__file__).resolve().parent.parent / 'LyngView/Assets.xcassets/AppIcon.brandassets'
LAYERS = ['Front.imagestacklayer', 'Play.imagestacklayer', 'Amp.imagestacklayer',
          'Back.imagestacklayer']


def contents(directory):
    return json.loads((directory / 'Contents.json').read_text(encoding='utf-8'))


def png_alpha(path):
    """Return dimensions and alpha extrema from a non-interlaced 8-bit RGBA PNG."""
    data = path.read_bytes()
    if data[:8] != b'\x89PNG\r\n\x1a\n':
        raise ValueError(f'{path}: invalid PNG signature')
    offset = 8
    header = None
    compressed = bytearray()
    ended = False
    while offset < len(data):
        if offset + 12 > len(data):
            raise ValueError(f'{path}: truncated PNG chunk')
        length = struct.unpack_from('>I', data, offset)[0]
        end = offset + 12 + length
        if end > len(data):
            raise ValueError(f'{path}: truncated PNG chunk')
        kind = data[offset + 4:offset + 8]
        payload = data[offset + 8:offset + 8 + length]
        crc = struct.unpack_from('>I', data, offset + 8 + length)[0]
        if zlib.crc32(kind + payload) != crc:
            raise ValueError(f'{path}: invalid {kind!r} CRC')
        if kind == b'IHDR':
            if header is not None or offset != 8 or length != 13:
                raise ValueError(f'{path}: invalid IHDR')
            header = struct.unpack('>IIBBBBB', payload)
        elif kind == b'IDAT':
            compressed.extend(payload)
        elif kind == b'IEND':
            if length or end != len(data):
                raise ValueError(f'{path}: invalid IEND')
            ended = True
            break
        offset = end
    if header is None or not ended:
        raise ValueError(f'{path}: incomplete PNG')
    width, height, depth, color, compression, filtering, interlace = header
    if not width or not height or (depth, color, compression, filtering, interlace) != (8, 6, 0, 0, 0):
        raise ValueError(f'{path}: expected non-interlaced 8-bit RGBA PNG')
    raw = zlib.decompress(compressed)
    stride = width * 4 + 1
    if len(raw) != stride * height:
        raise ValueError(f'{path}: invalid image data length')

    previous = bytearray(width)
    minimum, maximum = 255, 0
    for y in range(height):
        start = y * stride
        filter_type = raw[start]
        if filter_type > 4:
            raise ValueError(f'{path}: invalid PNG filter {filter_type}')
        row = bytearray(raw[start + 4:start + stride:4])
        for x in range(width):
            left = row[x - 1] if x else 0
            above = previous[x]
            upper_left = previous[x - 1] if x else 0
            if filter_type == 1:
                predictor = left
            elif filter_type == 2:
                predictor = above
            elif filter_type == 3:
                predictor = (left + above) // 2
            elif filter_type == 4:
                base = left + above - upper_left
                distances = (abs(base - left), abs(base - above), abs(base - upper_left))
                predictor = (left, above, upper_left)[distances.index(min(distances))]
            else:
                predictor = 0
            row[x] = (row[x] + predictor) & 255
        minimum = min(minimum, min(row))
        maximum = max(maximum, max(row))
        previous = row
    return (width, height), minimum, maximum


class IconCatalogTests(unittest.TestCase):
    def test_referenced_icon_layers(self):
        assets = contents(CATALOG)['assets']
        self.assertEqual(len(assets), 2)
        self.assertEqual({asset['size'] for asset in assets}, {'400x240', '1280x768'})
        for asset in assets:
            with self.subTest(asset=asset):
                self.assertEqual(asset['idiom'], 'tv')
                self.assertEqual(asset['role'], 'primary-app-icon')
                width, height = map(int, asset['size'].split('x'))
                stack = CATALOG / asset['filename']
                layers = contents(stack)['layers']
                self.assertEqual([layer['filename'] for layer in layers], LAYERS)
                scales = {'1x', '2x'} if width == 400 else {'1x'}
                for layer in layers:
                    image_set = stack / layer['filename'] / 'Content.imageset'
                    images = contents(image_set)['images']
                    self.assertEqual(len(images), len(scales), str(image_set))
                    self.assertEqual({image['scale'] for image in images}, scales, str(image_set))
                    for image in images:
                        with self.subTest(layer=layer['filename'], image=image):
                            self.assertEqual(image['idiom'], 'tv')
                            scale = int(image['scale'][:-1])
                            path = image_set / image['filename']
                            dimensions, minimum, maximum = png_alpha(path)
                            self.assertEqual(dimensions, (width * scale, height * scale), str(path))
                            if layer['filename'] == 'Back.imagestacklayer':
                                self.assertEqual(minimum, 255, f'{path}: background must be opaque')
                            else:
                                self.assertLess(minimum, 255, f'{path}: foreground must have transparency')
                                self.assertGreater(maximum, 0, f'{path}: foreground must have visible content')


if __name__ == '__main__':
    unittest.main()
