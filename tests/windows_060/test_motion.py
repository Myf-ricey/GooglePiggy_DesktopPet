"""Run from the project root via unittest discover -s tests/windows_060."""
import math
import tempfile
import time
import unittest
from dataclasses import replace
from pathlib import Path
from unittest.mock import patch

from animation_clock import load_manifest
from appearance import Transform
from codex_bridge import atomic_json
from pet_motion import Screen, FamilyMotion, pose_key
from pet_preferences import PhysicsSettings, seconds
from pig_physics import Material, CHILD_MASS, turn, FixedSteps
from windows_pet import WindowsPet
from windows_scene import _fit

ROOT = Path(__file__).resolve().parents[2]
ASSETS = ROOT/'assets/macos-resources'
MONITOR = Screen((0, 0, 2560, 1600), (0, 0, 2560, 1528), 1.5, 1.5)
SECOND = Screen((-1920, -300, 0, 780), (-1872, -300, 0, 780), 1., 1.5)
CLIPS = load_manifest(ASSETS)


def simulation(**kw):
    return FamilyMotion(ASSETS/'physics-shapes.json', PhysicsSettings(enabled=True, **kw),
                        [MONITOR, SECOND], (1240, 820), 1., 0)


class Motion(unittest.TestCase):
    def test_defaults_legacy_and_seconds(self):
        cfg = PhysicsSettings()
        self.assertFalse(cfg.enabled or cfg.auto_right)
        self.assertEqual((cfg.wait, cfg.variation), (600, 0))
        self.assertEqual([seconds(s, 7) for s in ('０', '１', '９９９', '１２３４', '', 'a', '2.4', '-4')],
                         [0, 1, 999, 999, 7, 7, 7, 0])
        legacy = {'PetPhysics.autoRighting.wait': 150, 'PetPhysics.autoRighting.variation': 3,
                  'PetPhysics.compliantContacts': False, 'PetPhysics.contactSoftness': .21,
                  'PetPhysics.enabled': True, 'PetPhysics.autoRighting.enabled': True}
        cfg = PhysicsSettings.from_dict(legacy)
        self.assertEqual((cfg.wait, cfg.variation, cfg.material.softness), (999, 180, .21))
        self.assertFalse(cfg.material.compliant)
        self.assertTrue(cfg.enabled and cfg.auto_right)
        self.assertEqual(cfg.reset(), PhysicsSettings(True, auto_right=True))
        legacy['PetPhysics.autoRighting.waitSeconds'] = 3
        self.assertEqual(PhysicsSettings.from_dict(legacy).wait, 3)

    def test_saved_settings_are_independent(self):
        with tempfile.TemporaryDirectory() as root:
            app = Path(root)/'appearance.json'
            app.write_bytes(b'{}')
            cfg = PhysicsSettings(True, Material(compliant=False, softness=.82), True, 999, 999)
            cfg.save(root)
            self.assertEqual(PhysicsSettings.load(root), cfg)
            self.assertEqual(app.read_bytes(), b'{}')
            self.assertEqual(sorted(p.name for p in Path(root).iterdir()), ['appearance.json', 'physics.json'])

    def test_multi_dpi_roundtrip_and_work_edges(self):
        for dpi in (1., 1.25, 1.5, 2.):
            for inset in ((48,0,0,0),(0,0,48,0),(0,48,0,0),(0,0,0,48)):
                l,t,r,b = SECOND.frame
                work = (l+inset[0],t+inset[1],r-inset[2],b-inset[3])
                s = Screen(SECOND.frame, work, dpi, 1.5)
                for pt in ((l,t),(r,b),(-55,-15),(0,0),(-1241,351)):
                    self.assertLess(math.dist(pt, s.pixel(s.world(pt))), 1e-8)
                self.assertLess(math.dist(work[:2], s.pixel(complex(s.arena.left,s.arena.ceiling))), 1e-8)
                self.assertLess(math.dist(work[2:], s.pixel(complex(s.arena.right,s.arena.floor))), 1e-8)
                for origin in ((-2333,255),(-300,-864),(1800,1100)):
                    box = (240, 14, 580, 368)
                    projected = _fit(Transform(2, -450, -380), box, work, origin, dpi).rect(box)
                    bounds = [v*dpi+origin[i%2] for i,v in enumerate(projected)]
                    self.assertTrue(bounds[0]>=work[0] and bounds[1]>=work[1]
                                    and bounds[2]<=work[2] and bounds[3]<=work[3], (bounds,work))

    def test_menu_keeps_motion_live_and_does_not_catch_up(self):
        a = simulation()
        for i in range(1,51):
            a.advance(i/50, 'idle')
        self.assertEqual(a.step_count, 180)
        a.family(['piglet'])
        a.main.body.wake()
        a.main.body.velocity = 170+60j
        a.set_menu_open(True, 1.)
        old = [m.pixels for m in a.members.values()]
        for i in range(1,11):
            a.advance(1+i/50, 'idle')
        self.assertEqual(a.step_count, 216)
        for start,member in zip(old,a.members.values()):
            self.assertGreater(math.dist(start,member.pixels),1.)
        a.set_menu_open(False, 1.2)
        a.advance(1.22, 'idle')
        self.assertEqual(a.step_count, 219)
        a.advance(125., 'idle')
        self.assertLessEqual(a.step_count, 228)

    def test_menu_blocks_new_hop_but_does_not_cancel_one_in_flight(self):
        a=simulation(auto_right=True,wait=0)
        b=a.main.body
        b.angle=math.pi
        b.rest=.4
        a.set_menu_open(True,0)
        a.advance(.02,'reading')
        self.assertIsNone(b.hop)
        a.set_menu_open(False,.03)
        a.advance(.04,'reading')
        self.assertIsNotNone(b.hop)
        a.set_menu_open(True,.05)
        a.advance(.07,'reading')
        self.assertIsNotNone(b.hop)
        a.set_menu_open(False,.08)

    def test_grab_position_during_pose_change(self):
        a=simulation()
        m=a.main
        m.body.angle=.67
        x,y=m.pixels
        pt=x+27,y-44
        self.assertTrue(a.begin('',pt,.1))
        for key,height,mirror in [('left',120,False),('left',110,True),('flat',125,False),
                                  ('flat',128,False), ('sleep_entry',121,False),('sleep_body',112,False)]:
            a.change_pose(key,height,mirror,False)
            origin=m.body.center+m.body.grab*turn(m.body.angle)
            self.assertLess(math.dist(pt,m.screen.pixel(origin)),1e-8)
        self.assertEqual(a.pose,'asleep')
        self.assertEqual(pose_key('flat',128,'flat',False),'flat')
        self.assertEqual(pose_key('flat',128,'upright',False),'upright')
        self.assertEqual(pose_key('flat',130,'flat',False),'upright')

    def test_short_throw_stop_and_cancel(self):
        for behavior in ('throw','stop','cancel'):
            a=simulation()
            m=a.main
            x,y=m.pixels
            self.assertTrue(a.begin('',(x,y+40),0))
            if behavior=='stop':
                a.move((x+82,y+40),.015)
                a.finish((x+82,y+40),.1)
            elif behavior=='cancel':
                a.move((x+82,y+40),.015)
                a.advance(.02,'idle')
                a.finish(None,.025,cancel=True)
            else:
                grab=a.finish((x+82,y+40),.02)
                self.assertTrue(grab.dragged)
                self.assertGreater(m.body.velocity.real,100)
                self.assertGreater(abs(m.body.spin),.1)
            if behavior!='throw':
                self.assertEqual((m.body.velocity,m.body.spin),(0j,0.))
            self.assertIsNone(a.finish(None,.03,cancel=True))
            self.assertIsNone(m.body.grab)

    def test_mixed_monitor_transfer_during_grab(self):
        a=simulation()
        self.assertEqual(MONITOR.world((0,0)),SECOND.world((0,0)))
        self.assertLess(SECOND.world((-1,2)).real,MONITOR.world((1,2)).real)
        a.family(['p'])
        m=a.members['p']
        before=m.pixels
        m.body.velocity=complex(-100,60)
        self.assertTrue(a.begin('p',before,.01))
        a.move((-958,220),.03)
        self.assertEqual(m.screen,SECOND)
        self.assertLess(math.dist(SECOND.pixel(a.grab.target),(-958,220)),1e-8)
        self.assertEqual(m.body.velocity,complex(-150,90))
        self.assertLess(math.dist(SECOND.pixel(a.grab.motion.samples[0][0]),before),1e-8)
        self.assertLessEqual(abs(a.grab.motion.velocity(.03)),3800.001)
        a.set_screens([MONITOR],1)
        self.assertEqual(m.screen,MONITOR)
        a.finish(None,1.1,cancel=True)

    def test_three_independent_pigs_and_removal(self):
        a=simulation()
        a.family(['a','b','c','d'])
        self.assertEqual(list(a.members),['','a','b','c'])
        identities=[m.body.identity for m in a.members.values()]
        self.assertEqual(len(set(identities)),4)
        self.assertEqual(len({id(m.clock) for m in a.members.values()}),4)
        held=a.members['c']
        self.assertAlmostEqual(held.body.collider.mass,.10368)
        self.assertEqual(held.body.collider.scale,.48)
        self.assertTrue(a.begin('c',held.pixels,1))
        a.family(['d','e','a'])
        self.assertEqual(set(a.members),{'','c','d','e'})
        self.assertIs(a.members['c'],held)
        a.resize(1.5)
        self.assertAlmostEqual(held.body.collider.scale,.72)
        a.finish(None,2,cancel=True)
        a.family([])
        self.assertEqual(list(a.members),[''])

    def test_dialog_freezes_and_defers_auto_hop(self):
        a=simulation(auto_right=True,wait=0)
        b=a.main.body
        b.angle=math.pi
        b.rest=.4
        p=b.center
        a.advance(.02,'reading',dialog=True)
        self.assertEqual(b.center,p)
        self.assertIsNone(b.hop)
        self.assertEqual(a.main.clock.deadline,.02)
        a.advance(1.,'reading',pending_click=True)
        a.advance(1.01,'reading')
        self.assertIsNotNone(b.hop)
        a.advance(1.035,'reading')
        self.assertTrue(a.begin('',a.main.pixels,1.04))
        self.assertIsNone(b.hop)

    def test_auto_hop_waits_for_standing_pose_and_handles_zero_gravity(self):
        a=simulation(material=Material(gravity=0),auto_right=True,wait=0)
        m=a.main
        b=m.body
        b.angle=math.pi
        b.rest=.4
        a.advance(.05,'sleep_entry')
        self.assertIsNone(b.hop)
        a.advance(.07,'reading')
        self.assertEqual(b.hop.gravity,850)
        for i in range(1,101):
            a.advance(.07+.02*i,'reading')
        self.assertIsNone(b.hop)
        self.assertAlmostEqual(b.angle,0)
        self.assertTrue(b.standing)

    def test_softness_zero_and_disabled_are_distinct(self):
        results=[]
        for compliant in (True,False):
            a=simulation(material=Material(softness=0,compliant=compliant))
            b=a.main.body
            b.velocity=-1250j
            hits=[]
            for i in range(1,35):
                a.advance(i*.02,'idle')
                hits.append(a.main.compression(i*.02))
            results.append(max(hits))
        self.assertGreater(results[0],0)
        self.assertEqual(results[1],0)


class Permissions(unittest.TestCase):
    def setUp(self):
        t=tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.root=Path(t.name)
        self.pet=WindowsPet(CLIPS,self.root/'report.json',ROOT,self.root/'codex-status.json',False)
        self.when=time.time()-1
        self.add('A')
        self.pet.store.reconcile(time.time())

    def add(self,root,event='UserPromptSubmit',child='',turn='t'):
        self.when+=.005
        self.pet.store.ingest(dict(session_id=root,agent_id=child,turn_id=turn,event=event),self.when)

    def request(self,root,tag,child='',turn='t',**values):
        obj=dict(session_id=root,agent_id=child,turn_id=turn,request_id=tag,created_at=tag,**values)
        atomic_json(self.pet._permission_request_path(tag),obj)
        self.pet._sync_family_permission()

    def test_hold_keeps_latest_live_family_and_permission(self):
        p=self.pet
        self.add('A','SubagentStart','small')
        p.physics_grab_id=p.focused_child='small'
        p._sync_selection_grab()
        self.add('B')
        self.add('C')
        self.add('C','Stop')
        p.store.reconcile(time.time())
        self.assertEqual(p.store.selected,'A')
        self.request('B','pending',summary='请先读完此模拟请求。'*100)
        self.request('A','another')
        self.assertEqual(p.permission_request_id,'pending')
        p.compose('question',0)
        p._write_permission_decision('allow')
        self.assertFalse(p._permission_response_path('pending').exists())
        p.physics_grab_id=None
        p._sync_selection_grab()
        self.assertEqual((p.store.selected,p.focused_child),('B',''))
        p.permission_page=999
        p.compose('question',0)
        p._write_permission_decision('allow')
        self.assertTrue(p._permission_response_path('pending').is_file())
        p._sync_family_permission()
        self.assertEqual(p.permission_request_id,'another')

    def test_unmatched_expired_dead_wrong_and_already_answered(self):
        p=self.pet
        self.request('absent','unknown')
        self.request('A','expired',expires_at='2014-05-10T00:00:00Z')
        self.request('A','wrong',turn='x')
        self.request('A','dead',hook_pid=4294967294)
        atomic_json(p._permission_response_path('answered'),dict(request_id='answered',decision='deny'))
        self.request('A','answered')
        self.assertFalse(p.permission_request)
        self.assertTrue(p._permission_response_path('answered').exists())

    def test_changed_request_cannot_reuse_a_button_press(self):
        p=self.pet
        self.request('A','live',summary='短文')
        p.compose('question',0)
        self.assertIn('live',p.permission_viewed)
        atomic_json(p._permission_request_path('live'),dict(request_id='live',session_id='A',turn_id='t',summary='替换内容'))
        p._write_permission_decision('allow')
        self.assertFalse(p._permission_response_path('live').exists())
        self.request('A','second')
        p._permission_request_path('live').unlink()
        p._write_permission_decision('deny')
        self.assertEqual(p.permission_request_id,'second')
        self.assertFalse(p._permission_response_path('second').exists())

    def test_update_gates_wait_on_child_then_release(self):
        p=self.pet
        p.physics_grab_id='small'
        p.update_startup_done=True
        p.update_package=Path('test-package')
        p.update_notice=type('Notice',(),{'phase':'ready'})()
        with patch('windows_pet.threading.Thread') as job,patch.object(p,'_fit_update_notice'):
            p._poll_update()
            job.assert_not_called()
            p.physics_grab_id=None
            p._poll_update()
            job.assert_called_once()
        p.update_helper_started=time.monotonic()
        p.update_helper_job=self.root/'install-job.json'
        (self.root/'helper-ready.json').touch()
        p.physics_grab_id='child'
        with patch('windows_pet.win.user32.DestroyWindow') as destroy,patch.object(p,'_fit_update_notice'):
            p._poll_update()
            destroy.assert_not_called()
            p.physics_grab_id=None
            p._poll_update()
            destroy.assert_called_once()
