"""Studio, asset ingestion, keyboard/handle gestures and real image compositing."""
import json
import math
import os
import tempfile
import unittest
from dataclasses import replace
from pathlib import Path
from unittest.mock import patch

from PIL import Image, ImageChops
from PySide6.QtCore import QPoint, QPointF, Qt, QMimeData, QUrl
from PySide6.QtGui import QDropEvent, QDragEnterEvent
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QApplication

from animation_clock import load_manifest
from desktop_art import DesktopArt
from pet_preferences import PhysicsSettings, Library
from physics_panel import PhysicsPanel
from pig_wardrobe import Session, Outfit, Edit
from wardrobe_panel import WardrobePanel
from wardrobe_preview import Drag
from wardrobe_render import Renderer
from window_raster import Rasterizer, native_image
from pet_motion import FamilyMotion, Screen
from pig_physics import Impact


ROOT = Path(__file__).resolve().parents[2]
ASSETS = ROOT/'assets'
CLIPS = load_manifest(ASSETS/'macos-resources')
EXAMPLE = Outfit({'head':'berry-beret','face':'brass-round','back':'daisy-bunch'})
SVG = ('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 64">'
       '<defs><linearGradient id="g"><stop offset="0" stop-color="#88f"/>'
       '<stop offset="1" stop-color="#ffa"/></linearGradient></defs>'
       '<path fill="url(#g)" d="M0 0 L32 32 L0 64 Z"/></svg>')


def app():
    global _app
    _app = QApplication.instance() or QApplication([])
    _app.setStyle('Fusion')
    return _app


class Temporary(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = app()

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.events = []

    def make_png(self, name='我的 头饰.png', size=(48,16)):
        p=self.root/name
        Image.new('RGBA',size,(34,123,255,174)).save(p,'PNG')
        return p


class Images(Temporary):
    def test_native_rotation_and_contact_mapping(self):
        screen=Screen((0,0,2560,1600),(0,0,2560,1528),1.5,1.5)
        family=FamilyMotion(ASSETS/'macos-resources/physics-shapes.json',PhysicsSettings(True),
                            [screen],(930,760),1,0)
        member=family.main
        library=Library(ASSETS,self.root)
        library.apply(EXAMPLE)
        art=DesktopArt(library)
        raster=Rasterizer()
        sprite=art.sprite(CLIPS,'idle',0)
        import pig_pet
        source=native_image(sprite.image)
        self.assertEqual(bytes(source.constBits()),pig_pet.premultiplied_bgra(sprite.image))
        for angle in (-2.2,-.5,0,1.7,math.pi):
            for compression in (False,True):
                member.body.angle=angle
                member.impact=Impact(23-60j, .6+.8j, 850, .55, .5) if compression else None
                for factor in (.48,.72,1.,1.5,2.):
                    a=art.rendered(sprite,member,.018,factor)
                    b=raster.render(sprite,member,.018,factor)
                    self.assertEqual(a.bounds,b.bounds)
                    native=Image.frombytes('RGBa',b.size,b.pixels,'raw','BGRa')
                    diff=ImageChops.difference(a.image.convert('RGBa'),native)
                    # Compare in premultiplied space to avoid amplification at alpha=1.
                    from PIL.ImageStat import Stat
                    self.assertLess(max(Stat(diff).mean),2.0,(angle,compression,factor))

    def test_prefetched_frames_equal_direct_frames_and_are_bounded(self):
        lib=Library(ASSETS,self.root)
        lib.apply(EXAMPLE)
        art=DesktopArt(lib)
        try:
            for key in ('reading','carrot','flat','left'):
                clip=CLIPS[key]
                mirror=key=='left'
                art.prepare_next(clip,0,mirror)
                self.assertLessEqual(len(art.pending),4)
                for future in art.pending.values():
                    future.result(timeout=5)
                actual=art.sprite(CLIPS,key,1,mirror)
                direct=art.dress(clip.frames[1],clip.frames.specs[1]['file'])
                if mirror:
                    direct=direct.flip()
                self.assertEqual(actual.bounds,direct.bounds)
                self.assertEqual(actual.image.tobytes(),direct.image.tobytes())
        finally:
            art.close()
        self.assertIsNone(art.worker)
        self.assertFalse(art.pending)

    def test_import_valid_svg_is_local_raster_only(self):
        path=self.root/'我的 装扮.svg'
        path.write_text(SVG,encoding='utf-8')
        lib=Library(ASSETS,self.root)
        key=lib.import_file(path,'back')
        item=lib.kit.items[key]
        self.assertEqual(item['name'],'我的 装扮')
        self.assertEqual(item['size'], [32.,64.])
        self.assertEqual(item['fit']['width'],102)
        with Image.open(item['png']) as im:
            self.assertEqual((im.format,im.size),('PNG',(128,256)))
            self.assertGreater(im.getpixel((20,123))[3],0)
        self.assertEqual(Library(ASSETS,self.root).saved.worn,{})
        self.assertNotIn(str(path),lib.path.read_text(encoding='utf-8'))

    def test_png_2048_and_long_name(self):
        lib=Library(ASSETS,self.root)
        p=self.make_png('中'*48+'.PNG',(2048,103))
        key=lib.import_file(p,'face')
        self.assertEqual(lib.kit.items[key]['fit']['width'],92)
        self.assertEqual(len(lib.kit.items[key]['name']),42)
        self.assertRegex(key,'^[0-9a-f]{32}$')
        self.assertEqual(lib.kit.items[key]['slot'],'face')

    def test_size_type_animation_and_empty_file_rejected(self):
        lib=Library(ASSETS,self.root)
        oversize=self.make_png('large.png',(2049,3))
        fake=self.make_png('fake.svg')
        disguised=self.root/'bad.png'
        Image.new('RGB',(14,14)).save(disguised,'JPEG')
        gif=self.root/'jump.png'
        Image.new('RGB',(14,14),'red').save(gif,save_all=True,append_images=[Image.new('RGB',(14,14),'blue')])
        empty=self.root/'zero.png'
        empty.touch()
        for name,limit in [('many.png',5_000_000),('many.svg',1_000_000)]:
            (self.root/name).write_bytes(b'x'*(limit+1))
        for p in [oversize,fake,disguised,gif,empty,self.root/'many.png',self.root/'many.svg']:
            with self.subTest(file=p),self.assertRaises((ValueError,OSError)):
                lib.import_file(p,'face')
        self.assertFalse(lib.path.exists())

    def test_nonstatic_svg_not_sent_to_renderer(self):
        lib=Library(ASSETS,self.root)
        p=self.root/'blocked.svg'
        bad = ['<script/>','<image href="https://example.invalid/image"/>','<style>rect{opacity:0}</style>',
               '<path onload="run()"/>','<rect fill="url(file:///outside.png)"/>',
               '<use href="#self"/>','<animate/>','<foreignObject/>','<path/>'*2401,
               '<g>'*49+'</g>'*49]
        docs=['<svg width="55" height="50">'+element+'</svg>' for element in bad]
        docs.extend(['<!DOCTYPE svg>'+SVG,'<?xml-stylesheet href="file"/> '+SVG,
                     '<!DOCTYPE svg [<!ENTITY a "value">]>'+SVG,
                     '<svg width="2049" height="1"/>','<svg viewBox="0 0 inf 0"/>'])
        with patch('pet_preferences.decode_asset') as render:
            for i,doc in enumerate(docs):
                p.write_text(doc,encoding='utf8')
                with self.subTest(index=i), self.assertRaises(ValueError):
                    lib.import_file(p,'face')
            render.assert_not_called()

    def test_failed_import_and_apply_preserve_last_library(self):
        lib=Library(ASSETS,self.root)
        lib.import_file(self.make_png(),'face')
        lib.apply(EXAMPLE)
        before={p:p.read_bytes() for p in lib.path.parent.rglob('*') if p.is_file()}
        count=len(lib.kit.items)
        with patch('pet_preferences.atomic_json',side_effect=PermissionError('read-only')):
            with self.assertRaises(PermissionError):
                lib.import_file(self.make_png('新帽子.png'),'head')
            with self.assertRaises(PermissionError):
                lib.apply(Outfit())
        self.assertEqual(before,{p:p.read_bytes() for p in lib.path.parent.rglob('*') if p.is_file()})
        self.assertEqual(lib.saved,EXAMPLE)
        self.assertEqual(len(lib.kit.items),count)

    def test_desktop_matches_reference_and_never_edits_original(self):
        lib=Library(ASSETS,self.root)
        lib.apply(EXAMPLE)
        art, reference=DesktopArt(lib), Renderer(lib.kit)
        for key,idx in (('idle',0),('flat',35),('left',12),('carrot',4),('reading',97),('jump',25)):
            frame=CLIPS[key].frames[idx]
            original=frame.tobytes()
            name=CLIPS[key].frames.specs[idx]['file']
            sprite=art.sprite(CLIPS,key,idx)
            actual=Image.new('RGBA',(640,640))
            actual.alpha_composite(sprite.image,(sprite.x,sprite.y))
            expected=reference.desktop(name,frame,EXAMPLE)
            self.assertIsNone(ImageChops.difference(actual,expected).getbbox(alpha_only=False),key)
            self.assertEqual(frame.tobytes(),original)
        left=art.sprite(CLIPS,'left',12)
        right=art.sprite(CLIPS,'left',12,mirror=True)
        self.assertEqual(left.x+left.image.width+right.x,820)
        self.assertEqual(left.image.transpose(Image.Transpose.FLIP_LEFT_RIGHT).tobytes(),right.image.tobytes())
        reference.close()

    def test_sword_extends_past_640_and_does_not_cover_body(self):
        lib=Library(ASSETS,self.root)
        lib.apply(Outfit({'back':'back-longsword'},{'back-longsword':Edit(100,100,2.2,0)}))
        art=DesktopArt(lib)
        piece=art.sprite(CLIPS,'idle',0)
        self.assertTrue(piece.bounds[2]>640 or piece.bounds[3]>640)
        self.assertLessEqual(piece.bounds[2],art.bounds[2]+2)
        lib.apply(Outfit({'back':'back-longsword'}))
        piece=DesktopArt(lib).sprite(CLIPS,'idle',0)
        body=CLIPS['idle'].frames[0]
        for x,y in ((391,504),(419,518),(450,502)):
            self.assertEqual(piece.image.getpixel((x-piece.x,y-piece.y)),body.getpixel((x,y)))

    def test_alternating_slots_and_untrusted_import_id(self):
        lib=Library(ASSETS,self.root)
        lib.path.parent.mkdir()
        lib.path.write_text(json.dumps(dict(worn=['head','berry-beret','face','brass-round'],
                                             imports=[dict(id='../outside',slot='head',size=[5,5])],
                                             placement={'brass-round':{'x':float('nan'),'scale':1.12}})))
        lib=Library(ASSETS,self.root)
        self.assertEqual(len(lib.kit.items),20)
        self.assertEqual(lib.saved.worn['head'],'berry-beret')
        self.assertEqual(lib.saved.placement['brass-round'],Edit(scale=1.12))


class Studio(Temporary):
    def setUp(self):
        super().setUp()
        self.w=WardrobePanel(ASSETS,self.root,lambda:self.events.append(1))
        self.addCleanup(self.w.close)
        self.w.show()
        self.w.setFixedSize(1000,636)
        self.app.processEvents()

    def click(self,btn):
        QTest.mouseClick(btn,Qt.MouseButton.LeftButton)
        self.app.processEvents()

    def test_hidden_preview_drops_queued_frames_then_resumes(self):
        w=self.w
        w.play(next(a for a in w.library.kit.actions if a[0]=='reading'))
        cache=w.stage.frames
        with cache.lock:
            cache.prefetch(list(cache.entries)[1300:1309])
            w.hide()
        cache.worker.submit(lambda:None).result(timeout=5)
        self.assertFalse(w.stage.clock.isActive())
        self.assertEqual((cache.used,len(cache.frames),len(cache.pending)),(0,0,0))
        self.assertIsNone(w.stage.plate)
        w.show()
        self.app.processEvents()
        w.stage.grab()
        self.assertTrue(w.stage.clock.isActive())
        with cache.lock:
            self.assertGreater(cache.used,0)
            self.assertEqual(cache.used,sum(f.sizeInBytes() for f in cache.frames.values()))
            self.assertLessEqual(cache.used,34*1024*1024)
            self.assertLessEqual(len(cache.frames),70)

    def test_slots_apply_and_cancel(self):
        w=self.w
        self.assertFalse(w.session.draft.worn)
        for s,n in zip(('head','face','back'),(8,7,5)):
            self.click(w.tabs[s])
            self.assertEqual(len(w.tiles),n)
            self.click(w.tiles[EXAMPLE.worn[s]])
            self.assertTrue(w.session.editable)
        self.click(w.dock['head'])
        self.click(w.disclose)
        self.assertFalse(w.session.editable)
        self.assertEqual(w.selected,'berry-beret')
        self.click(w.tiles['berry-beret'])
        self.assertTrue(w.session.editable)
        self.click(w.compare)
        self.assertFalse(w.apply_button.isEnabled())
        w.apply()
        self.assertFalse(w.library.path.exists())
        self.click(w.compare)
        self.click(w.apply_button)
        self.assertEqual(Library(ASSETS,self.root).saved,EXAMPLE)
        self.assertEqual(self.events,[1])
        self.assertFalse(w.stage.clock.isActive())
        self.assertEqual(w.stage.frames.used,0)
        second=WardrobePanel(ASSETS,self.root,lambda:self.events.append(1))
        second.select('indigo-cap')
        second.discard()
        self.assertEqual(Library(ASSETS,self.root).saved,EXAMPLE)

    def test_positions_keyboard_retained_per_item_reset_and_unwear(self):
        w=self.w
        self.click(w.tiles['berry-beret'])
        values={'x':'＋２６','y':'−１３','scale':'１３５％','angle':'２４°'}
        for field,val in values.items():
            entry=w.controls[field][1]
            entry.setText(val)
            QTest.keyClick(entry,Qt.Key.Key_Return)
        expected=Edit(26,-13,1.35,24)
        self.assertEqual(w.session.draft.placement[w.selected],expected)
        for text in ('nan','-inf','???',''):
            entry.setText(text)
            entry.commit()
            self.assertEqual(w.session.draft.placement[w.selected],expected)
        QTest.keyClick(entry,Qt.Key.Key_Up,Qt.KeyboardModifier.ShiftModifier)
        self.assertEqual(w.session.draft.placement[w.selected].angle,34)
        self.click(w.tiles['indigo-cap'])
        self.click(w.tiles['berry-beret'])
        self.assertEqual(w.session.draft.placement[w.selected].angle,34)
        self.click(w.reset)
        self.assertEqual(w.session.draft.placement[w.selected],Edit())
        self.click(w.remove)
        self.assertFalse(w.session.draft.worn)

    def test_all_actions_lock_controls_and_preserve_draft(self):
        w=self.w
        w.select('berry-beret')
        w.adjust('angle',13)
        original=w.session.draft.copy()
        self.assertEqual(len(w.choices),22)
        for action in w.library.kit.actions:
            w.play(action)
            self.assertTrue(w.stage.clock.isActive())
            self.assertFalse(w.stage.piece())
            self.assertFalse(w.tiles['indigo-cap'].isEnabled())
            w.adjust('x',55)
            w.edit(Edit(70))
            w.select('indigo-cap')
            w.select(None)
            w.category('face')
            w.apply()
            w.show_import()
            QTest.keyClick(w.controls['angle'][1],Qt.Key.Key_Up)
            self.click(w.tiles['indigo-cap'])
            self.assertFalse(w.importer)
            self.assertEqual(w.session.slot,'head')
            self.assertEqual(w.session.draft,original)
            self.assertFalse(w.library.path.exists())
            w.discard()
            self.assertFalse(w.stage.clock.isActive())
            self.assertTrue(w.session.editable)
            self.assertEqual(w.session.draft,original)

    def test_typed_rotation_is_kept_when_dragging_without_enter(self):
        w=self.w
        w.select('indigo-cap')
        field=w.controls['angle'][1]
        self.click(field)
        field.selectAll()
        QTest.keyClicks(field,'31')
        stage=w.stage
        piece=stage.piece()
        p=QPoint(*[round(v) for v in stage.camera.point(piece.x,piece.y)])
        QTest.mousePress(stage,Qt.LeftButton,Qt.NoModifier,p)
        QTest.mouseMove(stage,p+QPoint(13,0),3)
        QTest.mouseRelease(stage,Qt.LeftButton,Qt.NoModifier,p+QPoint(13,0))
        self.assertEqual(w.session.draft.placement[w.selected].angle,31)

    def test_real_handle_drag_move_scale_rotate_and_snap(self):
        w=self.w
        w.select('berry-beret')
        stage=w.stage
        def point(xy):
            return QPoint(*[round(v) for v in stage.camera.point(*xy)])
        def drag(a,b):
            QTest.mousePress(stage,Qt.MouseButton.LeftButton,Qt.KeyboardModifier.NoModifier,a)
            self.assertIsNotNone(stage.drag)
            QTest.mouseMove(stage,b,5)
            QTest.mouseRelease(stage,Qt.MouseButton.LeftButton,Qt.KeyboardModifier.NoModifier,b)
            self.assertIsNone(stage.snapped)
        p=stage.piece()
        a=point((p.x,p.y))
        drag(a,a+QPoint(36,-17))
        self.assertGreater(w.session.draft.placement[w.selected].x,18)
        p=stage.piece()
        corner=p.corners(4)[2]
        drag(point(corner),point((p.x+1.3*(corner[0]-p.x),p.y+1.3*(corner[1]-p.y))))
        self.assertAlmostEqual(w.session.draft.placement[w.selected].scale,1.3,delta=.03)
        p=stage.piece()
        radius=p.height/2+20
        a=point(p.local_to_world(0,-radius))
        b=point((p.x+radius,p.y))
        drag(a,b)
        self.assertAlmostEqual(stage.piece().angle,90,delta=.01)
        p=stage.piece()
        edit=w.session.draft.placement[w.selected]
        origin=complex(p.x,p.y)
        g=Drag('rotate',origin+50,p,edit,w.library.kit.anchors[stage.frame[0]])
        for degrees,previous,alt,target in [(4,None,False,90),(7,90,False,90),(9,90,False,None),(2,None,True,None)]:
            angle=math.radians(degrees)
            result,snap=g.result(origin+50*complex(math.cos(angle),math.sin(angle)),previous,alt)
            self.assertEqual(snap,target)
            if alt:
                self.assertAlmostEqual(result.angle,edit.angle+degrees)

    def test_click_import_and_drop_pin_category_and_survive_cancel(self):
        w=self.w
        w.category('face')
        self.click(w.add)
        imp=w.importer
        path=self.make_png()
        with patch('wardrobe_panel.QFileDialog.getOpenFileName',return_value=(str(path),'PNG')):
            self.click(imp.zone)
        self.assertEqual(w.session.slot,'face')
        self.assertEqual(len(w.tiles),8)
        w.category('head')
        self.click(w.add)
        imp=w.importer
        svg=self.root/'帽子 02.svg'
        svg.write_text(SVG,encoding='utf8')
        mime=QMimeData()
        mime.setUrls([QUrl.fromLocalFile(str(svg))])
        args=(Qt.DropAction.CopyAction,mime,Qt.MouseButton.LeftButton,Qt.KeyboardModifier.NoModifier)
        enter=QDragEnterEvent(QPointF(210,110),*args)
        self.app.sendEvent(imp,enter)
        self.assertTrue(enter.isAccepted())
        drop=QDropEvent(QPointF(210,110),*args)
        self.app.sendEvent(imp,drop)
        self.assertTrue(drop.isAccepted())
        self.app.processEvents()
        self.assertEqual(w.session.slot,'head')
        self.assertEqual(len(w.tiles),9)
        self.assertEqual(w.library.kit.items[w.selected]['name'],'帽子 02')
        self.assertGreater(w.shelf.verticalScrollBar().value(),0)
        w.discard()
        lib=Library(ASSETS,self.root)
        self.assertFalse(lib.saved.worn)
        self.assertEqual(len(lib.imports),2)

    def test_readonly_library_keeps_window_and_original(self):
        w=self.w
        w.library.apply(EXAMPLE)
        original=w.library.path.read_bytes()
        w.select('indigo-cap')
        with patch('pet_preferences.atomic_json',side_effect=PermissionError('read-only')), \
                patch('wardrobe_panel.QMessageBox.warning') as alert:
            w.apply()
            alert.assert_called_once()
        self.assertTrue(w.isVisible())
        self.assertEqual(w.library.path.read_bytes(),original)
        self.assertFalse(self.events)


class Controls(Temporary):
    def test_switch_between_seconds_and_other_stepper_without_enter(self):
        PhysicsSettings(True,auto_right=True,wait=6).save(self.root)
        w=PhysicsPanel(self.root,lambda:self.events.append(1))
        self.addCleanup(w.close)
        w.show()
        w.activateWindow()
        self.app.processEvents()
        QTest.mouseClick(w.disclose,Qt.LeftButton)
        for key,text,other,expected in [('wait','23','variation',(23,1)),
                                         ('variation','7','wait',(24,7))]:
            field=w.durations[key][0]
            QTest.mouseClick(field,Qt.LeftButton)
            field.selectAll()
            QTest.keyClicks(field,text)
            QTest.mouseClick(w.durations[other][3],Qt.LeftButton)
            self.app.processEvents()
            cfg=PhysicsSettings.load(self.root)
            self.assertEqual((cfg.wait,cfg.variation),expected)
            self.assertEqual(tuple(int(w.durations[k][0].text()) for k in ('wait','variation')),expected)
        self.assertEqual(w.windowTitle(),'物理属性')

    def test_retired_items_leave_other_slots_and_imports_intact(self):
        lib=Library(ASSETS,self.root)
        key=lib.import_file(self.make_png(),'face')
        lib.apply(Outfit({'head':'indigo-cap','face':key,'back':'cloud-wing'},
                         {'indigo-cap':Edit(x=21),'pine-pack':Edit(y=42)}))
        fresh=Library(ASSETS,self.root)
        self.assertEqual(fresh.saved.worn,dict(head='indigo-cap',face=key))
        self.assertEqual(fresh.saved.placement,{'indigo-cap':Edit(x=21)})
        self.assertEqual([k for k,v in fresh.kit.items.items() if v['slot']=='back'],
                         ['back-longsword','carp-banner','honey-uke','daisy-bunch','star-wand'])
        collection=ASSETS/'macos-resources/wardrobe/collection'
        listed=json.loads((collection/'index.json').read_bytes())
        self.assertEqual({x['id'] for x in listed},{p.stem for p in collection.glob('*.png')})
        self.assertEqual(len(listed),16)
        self.assertTrue(all(x['id'] in fresh.kit.items for x in listed))

    def test_escape_reverts_entry_then_closes_settings(self):
        w=PhysicsPanel(self.root,lambda:self.events.append(1))
        self.addCleanup(w.close)
        w.show()
        w.master.click()
        w.disclose.click()
        w.auto.click()
        entry=w.durations['wait'][0]
        entry.setFocus()
        entry.setText('37')
        QTest.keyClick(entry,Qt.Key.Key_Escape)
        self.assertTrue(w.isVisible())
        self.assertEqual(entry.text(),'600')
        QTest.keyClick(w,Qt.Key.Key_Escape)
        self.assertFalse(w.isVisible())
        self.assertEqual(PhysicsSettings.load(self.root).wait,600)

    def test_real_fields_step_defaults_and_retention(self):
        w=PhysicsPanel(self.root,lambda:self.events.append(1))
        self.addCleanup(w.close)
        w.show()
        self.assertEqual((w.width(),w.height()),(448,278))
        self.assertFalse(w.flex.isEnabled())
        w.master.click()
        w.disclose.click()
        self.assertEqual(w.height(),438)
        w.auto.click()
        entry=w.durations['wait'][0]
        for text,expected in [('０',0),('１',1),('9999',999),('bad',999),('',999),('-1',0)]:
            entry.setText(text)
            QTest.keyClick(entry,Qt.Key.Key_Return)
            self.assertEqual(w.cfg.wait,expected)
        QTest.keyClick(entry,Qt.Key.Key_Up)
        self.assertEqual(w.cfg.wait,1)
        w.durations['wait'][3].click()
        self.assertEqual(w.cfg.wait,2)
        w.rows['softness'][1].setValue(69)
        w.flex.click()
        self.assertFalse(w.rows['softness'][1].isEnabled())
        self.assertEqual(w.cfg.material.softness,.69)
        w.master.click()
        self.assertEqual(PhysicsSettings.load(self.root).wait,2)
        w.master.click()
        w.restore.click()
        self.assertEqual(PhysicsSettings.load(self.root),PhysicsSettings(True,auto_right=True))
