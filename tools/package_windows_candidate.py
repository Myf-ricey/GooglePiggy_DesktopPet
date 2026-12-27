"""Package a tested Windows release and a main-baseline source overlay."""
import argparse
import hashlib
import json
import shutil
import uuid
import zipfile
import sys
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
from windows_update import make_manifest
from windows_pet import APP_BUILD,APP_VERSION
WINDOWS_VERSION=APP_VERSION.removesuffix('-windows')
RELEASE_NOTES=f'RELEASE-NOTES-v{WINDOWS_VERSION}-windows.md'
OVERLAY=[
    'tools/test_windows_edge_policy.py','tools/test_appearance_startup.py','tools/test_appearance_startup_runtime.py',
    'tools/test_animation_assets.py','tools/animation-assets-reference.json','windows_autostart.py','tools/autostart_registry.ps1','tools/test_autostart.py','tools/test_autostart_native.py','acceptance-start.cmd','appearance.py','appearance_window.py','tools/test_appearance_stability.py','tools/repro_appearance_stability.py','tools/test_appearance.py','tools/test_appearance_runtime.py','pig_pet.py','codex_bridge.py','animation_clock.py','family_store.py','leisure.py',
    'codex_observer.py','windows_directory_changes.py','windows_pet.py','pig_pet.spec','install.ps1','uninstall.ps1',
    'windows_animation_timer.py','tools/repro_update_input.py','tools/profile_windows_animation.py','tools/test_animation_performance.py',
    'build-release.ps1','README.md','README-WINDOWS.md','ASSET-NOTICE.md','WINDOWS-0.4-HANDOFF.md','VERSIONING.md',
    RELEASE_NOTES,'hooks/codex-pig-hook.ps1',
    'windows_update.py','update_notice.py','tools/test_windows_update.py',
    'tools/test_internal_memory.py','tools/test_windows_update_runtime.py','tools/prepare_windows_update.py',
    'requirements.txt','tools/test_compressed_rollout.py',
    'tools/test_state_audit.py',
    'tools/test_state_runtime.py','tools/test_handoff_053.py','tools/test_hidden_053_runtime.py',
    'tools/package_app_icon.py','tools/test_windows_port.py','tools/test_windows_runtime.py',
    'tools/package_windows_candidate.py','tools/smoke_test.py',
    'desktop_art.py','panel_host.py','pet_motion.py','pet_preferences.py','physics_panel.py','window_raster.py',
    'pig_physics.py','pig_wardrobe.py','wardrobe_controls.py','wardrobe_import.py',
    'wardrobe_panel.py','wardrobe_preview.py','wardrobe_render.py','windows_motion.py','windows_scene.py',
    'tests/windows_060/test_motion.py','tests/windows_060/test_wardrobe.py','tests/windows_060/test_startup_menu.py',
    'assets/macos-resources/physics-shapes.json',
]
for group in ('night', 'wardrobe-png', 'source-rgba/animations/flat', 'macos-resources/wardrobe'):
    OVERLAY.extend(p.relative_to(ROOT).as_posix() for p in sorted((ROOT/'assets'/group).rglob('*'))
                   if p.is_file() and p.suffix in {'.png', '.webp', '.svg', '.json'})


def zip_directory(directory,target):
    with zipfile.ZipFile(target,'w',zipfile.ZIP_DEFLATED,compresslevel=6) as archive:
        for path in sorted(directory.rglob('*')):
            if not path.is_file(): continue
            relative=path.relative_to(directory)
            if any(part in {'cache','qa','__pycache__','.git','build','dist','dist-candidate'} for part in relative.parts): continue
            if path.suffix in {'.log','.pyc'}: continue
            archive.write(path,relative.as_posix())


def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--baseline-source',required=True,type=Path)
    parser.add_argument('--source-commit',default='2f8e6a25c22c73332fd945fe844e43b7053d99c4')
    parser.add_argument('--version',default=WINDOWS_VERSION)
    parser.add_argument('--published',action='store_true')
    parser.add_argument('--portable-dir',type=Path,default=ROOT/'dist/GifPigDesktopPet')
    args=parser.parse_args()
    baseline=args.baseline_source.resolve()
    version=args.version
    if not all(part.isdigit() for part in version.split('.')) or len(version.split('.')) != 3:
        parser.error('--version must be a three-part numeric version')
    if len(args.source_commit) != 40 or any(c not in '0123456789abcdef' for c in args.source_commit):
        parser.error('--source-commit must be the published source commit SHA')
    if version != WINDOWS_VERSION:
        parser.error('--version must match the Windows app version')
    output=ROOT/('releases/windows-'+version)
    output.mkdir(parents=True,exist_ok=True)
    sha=args.source_commit
    stage=ROOT/'qa/source-staging'/uuid.uuid4().hex
    shutil.copytree(baseline,stage,ignore=shutil.ignore_patterns('*.zip','*.dmg','*.exe'))
    for name in OVERLAY:
        target=stage/name
        target.parent.mkdir(parents=True,exist_ok=True)
        shutil.copy2(ROOT/name,target)
    shutil.copytree(ROOT/'assets/icons',stage/'assets/icons',dirs_exist_ok=True)
    evidence_ignore=shutil.ignore_patterns('*.zip','*.patch','SHA256SUMS.txt','release-manifest.json','FINAL-PACKAGE-AUDIT.json','SOURCE-AUDIT.json','GITHUB-READY.md')
    shutil.copytree(output,stage/('releases/windows-'+version),dirs_exist_ok=True,ignore=evidence_ignore)
    provenance={'source_commit':sha,'windows_source_status':'published source commit' if args.published else 'local uncommitted candidate; not published',
        'overlay_sha256':{name:hashlib.sha256((ROOT/name).read_bytes()).hexdigest() for name in OVERLAY},
        'version':version+'-windows','build':APP_BUILD,'planned_tag':'v'+version+'-windows'}
    (stage/'WINDOWS-SOURCE-PROVENANCE.json').write_text(json.dumps(provenance,indent=2)+'\n',encoding='utf-8')
    portable=args.portable_dir.resolve()
    for name in ('README.md','README-WINDOWS.md','WINDOWS-0.4-HANDOFF.md',RELEASE_NOTES):
        shutil.copy2(ROOT/name,portable/name)
    shutil.copytree(output,portable/('releases/windows-'+version),dirs_exist_ok=True,ignore=evidence_ignore)
    (portable/'WINDOWS-SOURCE-PROVENANCE.json').write_text(json.dumps(provenance,indent=2)+'\n',encoding='utf-8')
    make_manifest(portable,version)
    targets=[(portable,output/('GooglePiggy-'+version+'-windows-x64.zip')),(stage,output/('GooglePiggy-'+version+'-source.zip'))]
    results=[]
    for directory,target in targets:
        zip_directory(directory,target)
        results.append({'file':target.name,'bytes':target.stat().st_size,'sha256':hashlib.sha256(target.read_bytes()).hexdigest()})
    results.append({'file':'pig_pet.exe','bytes':(portable/'pig_pet.exe').stat().st_size,'sha256':hashlib.sha256((portable/'pig_pet.exe').read_bytes()).hexdigest()})
    (output/'SHA256SUMS.txt').write_text(''.join(p['sha256']+'  '+p['file']+'\n' for p in results),encoding='ascii')
    provenance['artifacts']=results
    (output/'release-manifest.json').write_text(json.dumps(provenance,indent=2)+'\n',encoding='utf-8')
    print(json.dumps(provenance,indent=2))


if __name__=='__main__': main()
