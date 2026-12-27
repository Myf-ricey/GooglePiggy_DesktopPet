"""Versioned, per-status-directory settings for the desktop and its two panels."""
from __future__ import annotations

import json
import math
import os
import re
import unicodedata
import uuid
from dataclasses import asdict, dataclass
from io import BytesIO
from pathlib import Path

from PIL import Image

from codex_bridge import atomic_json
from pig_physics import Material, clamp
from pig_wardrobe import BOXES, SLOTS, Edit, Outfit, Wardrobe
from wardrobe_import import read_input


def number(value, default):
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        try:
            if math.isfinite(value):
                return value
        except OverflowError:
            pass
    return default


def seconds(value, fallback):
    text = unicodedata.normalize('NFKC', str(value)).strip().replace('−', '-')
    if not re.fullmatch(r'[+-]?[0-9]+', text):
        return fallback
    digits = text.lstrip('+-0')
    return 0 if text.startswith('-') else min(999, int(digits[:4] or 0))


def read_settings(path):
    try:
        data = json.loads(Path(path).read_text(encoding='utf-8-sig'))
        if isinstance(data, dict):
            return data
    except FileNotFoundError:
        return {}
    raise ValueError('设置文件格式不正确')


# field, label, maximum, slider ticks per unit
SLIDERS = (
    ('gravity', '重力 g', 2400, 1),
    ('restitution', '弹性系数', 1, 100),
    ('friction', '碰撞摩擦系数', 1, 100),
    ('softness', '碰撞柔度', 1, 100),
    ('rolling_resistance', '滚动阻力', .30, 100),
    ('grip_damping', '抓点转动阻尼', 26, 100),
)


@dataclass(frozen=True)
class PhysicsSettings:
    enabled: bool = False
    material: Material = Material()
    auto_right: bool = False
    wait: int = 600
    variation: int = 0

    def reset(self):
        return PhysicsSettings(self.enabled, auto_right=self.auto_right)

    @classmethod
    def from_dict(cls, data):
        def duration(key, default):
            prefix = 'PetPhysics.autoRighting.'
            for suffix in (key + 'Seconds', prefix + key + 'Seconds'):
                if suffix in data:
                    return seconds(data[suffix], default)
            for suffix in (key, prefix + key):
                if suffix in data:
                    return min(999, 60 * min(120, seconds(data[suffix], default // 60)))
            return default

        raw = data.get('material', data)
        if not isinstance(raw, dict):
            raw = {}
        aliases = {'softness': 'contactSoftness', 'rolling_resistance': 'rollingResistance',
                   'grip_damping': 'gripDamping'}
        params = {}
        for key, _, limit, _ in SLIDERS:
            fallback = data.get('PetPhysics.' + aliases.get(key, key))
            params[key] = clamp(number(raw.get(key, fallback), getattr(Material(), key)), 0, limit)
        params['compliant'] = raw.get('compliant', data.get('PetPhysics.compliantContacts')) is not False
        return cls(data.get('enabled', data.get('PetPhysics.enabled')) is True, Material(**params),
                   data.get('autoRight', data.get('PetPhysics.autoRighting.enabled')) is True,
                   duration('wait', 600), duration('variation', 0))

    @classmethod
    def load(cls, state):
        return cls.from_dict(read_settings(Path(state) / 'physics.json'))

    def save(self, state):
        atomic_json(Path(state) / 'physics.json', {
            'version': 1, 'enabled': self.enabled, 'material': asdict(self.material),
            'autoRight': self.auto_right, 'waitSeconds': self.wait, 'variationSeconds': self.variation,
        })


def decode_asset(data, ext, size):
    """Rasterize only the validated subset. No URL, WebView, font or file resolver."""
    if ext == '.png':
        with Image.open(BytesIO(data), formats=['PNG']) as source:
            if source.size != size or source.n_frames != 1:
                raise ValueError('图片尺寸不符')
            return source.convert('RGBA')
    if ext != '.svg':
        raise ValueError('不支持的装扮类型')
    # Parse the very same immutable bytes checked by read_input. Qt receives
    # bytes with no base URL. The allowlist excludes image/use/text/style/href.
    from PySide6.QtCore import QByteArray, QRectF
    from PySide6.QtGui import QImage, QPainter
    from PySide6.QtSvg import QSvgRenderer, QtSvg
    from wardrobe_import import check_static_svg
    if check_static_svg(data) != size:
        raise ValueError('矢量图尺寸不符')
    renderer = QSvgRenderer()
    renderer.setOptions(QtSvg.Option.DisableSMILAnimations | QtSvg.Option.DisableCSSAnimations)
    if not renderer.load(QByteArray(data)) or not renderer.isValid() or renderer.animated():
        raise ValueError('无法解码静态 SVG')
    # Keep small vector imports crisp at 2x/3x display scaling.
    factor = min(4.0, 2048 / max(size))
    w, h = [max(1, round(n * factor)) for n in size]
    dest = QImage(w, h, QImage.Format.Format_RGBA8888)
    dest.fill(0)
    painter = QPainter(dest)
    try:
        renderer.render(painter, QRectF(0, 0, w, h))
    finally:
        painter.end()
    if dest.isNull() or dest.width() != w or dest.height() != h or max(w, h) > 2048:
        raise ValueError('SVG 渲染尺寸不符')
    return Image.frombytes('RGBA', (w, h), bytes(dest.constBits()))


def _item(key, slot, name, size, path):
    w, h = size
    bw, bh = BOXES[slot]
    return dict(id=key, slot=slot, name=name, size=list(size), png=str(path),
                fit=dict(width=min(bw, bh * w / h), x=0, y=0, angle=0))


class Library:
    """Only generated IDs cross the file boundary. A cancelled draft never changes saved wear."""
    def __init__(self, assets, state):
        self.kit = Wardrobe(assets)
        self.path = Path(state) / 'wardrobe' / 'library.json'
        self.images = self.path.parent / 'images'
        self.imports = []
        data = read_settings(self.path)
        if data.get('version', 1) != 1:
            raise ValueError('无法读取此版本的衣柜，请保留原文件')
        records = data.get('imports', [])
        if not isinstance(records, list):
            raise ValueError('无法读取导入记录')
        for item in records:
            if not isinstance(item, dict):
                continue
            key, slot = item.get('id'), item.get('slot')
            size = item.get('size')
            if (not isinstance(key, str) or not re.fullmatch(r'[0-9a-f]{32}', key)
                    or slot not in SLOTS or not isinstance(size, list) or len(size) != 2
                    or not all(1 <= number(d, 0) <= 2048 for d in size)):
                continue
            self.imports.append(item)
            path = self.images / (key + '.png')
            if path.is_file() and not path.is_symlink():
                try:
                    with Image.open(path, formats=['PNG']) as im:
                        if im.n_frames != 1 or max(im.size) > 2048:
                            continue
                        im.verify()
                except (OSError, ValueError, SyntaxError, Image.DecompressionBombError):
                    # One missing or damaged import must not break the desktop.
                    # Keep its record intact in case a backup is restored.
                    continue
                self.kit.items[key] = _item(key, slot, str(item.get('name') or '装扮')[:42], size, path)
        worn = data.get('worn', {})
        # Swift can encode enum-key dictionaries as alternating keys and values.
        if isinstance(worn, list):
            worn = {s: k for s, k in zip(worn[::2], worn[1::2]) if isinstance(s, str)}
        edits = data.get('placement', {})
        if not isinstance(worn, dict) or not isinstance(edits, dict):
            raise ValueError('衣柜搭配数据格式不正确')
        self.saved = Outfit()
        for slot, key in worn.items():
            if (slot in SLOTS and isinstance(key, str) and key in self.kit.items
                    and self.kit.items[key]['slot'] == slot):
                self.saved.worn[slot] = key
        for key, values in edits.items():
            if key in self.kit.items and isinstance(values, dict):
                self.saved.placement[key] = Edit(**{
                    k: number(values.get(k), v) for k, v in asdict(Edit()).items()
                }).bounded()

    def _write(self, outfit, imports):
        atomic_json(self.path, dict(version=1, imports=imports, worn=outfit.worn,
                                    placement={k: asdict(e.bounded()) for k, e in outfit.placement.items()}))

    def apply(self, draft):
        self._write(draft, self.imports)
        self.saved = draft.copy()

    def import_file(self, path, slot):
        if slot not in SLOTS:
            raise ValueError('请选择装扮类别')
        try:
            data, ext, size, name = read_input(path)
        except Image.DecompressionBombError as error:
            raise ValueError('图片尺寸超出上限') from error
        image = decode_asset(data, ext, size)
        if min(image.size) < 1 or max(image.size) > 2048 or not image.getbbox():
            raise ValueError('装扮需要包含可见图形，长边不超过 2048 像素')
        key = uuid.uuid4().hex
        target = self.images / (key + '.png')
        record = dict(id=key, name=name or '装扮', slot=slot, size=list(size))
        self.images.mkdir(parents=True, exist_ok=True)
        temp = target.with_suffix('.tmp')
        try:
            with temp.open('xb') as stream:
                image.save(stream, 'PNG')
            os.replace(temp, target)
            try:
                self._write(self.saved, self.imports + [record])
            except Exception:
                target.unlink(missing_ok=True)
                raise
        finally:
            temp.unlink(missing_ok=True)
        self.imports.append(record)
        self.kit.items[key] = _item(key, slot, record['name'], size, target)
        return key
